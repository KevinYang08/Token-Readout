import fs from 'node:fs'
import {homedir,tmpdir} from 'node:os'
import {DatabaseSync} from 'node:sqlite'
import {createHash} from 'node:crypto'
import {basename,isAbsolute,join,resolve} from 'node:path'
export const hash=(...parts)=>createHash('sha256').update(JSON.stringify(parts)).digest('hex')
export const num=x=>Number.isSafeInteger(x)&&x>=0?x:null
export const fields=['inputTokens','outputTokens','cacheReadTokens','cacheWriteTokens','reasoningTokens','totalTokens']
// Only the display name and a path fingerprint may leave an adapter. Never
// resolve symlinks, walk a workspace, or try to infer a project from messages.
export function projectHint(value){
  if(typeof value!=='string'||!isAbsolute(value)||value.length>4096||/[\p{Cc}\p{Cf}]/u.test(value))return
  const folder=resolve(value).normalize('NFC')
  if(folder===homedir().normalize('NFC')||folder==='/'||folder==='/Users'||folder==='/private/tmp'||folder==='/tmp')return
  const name=basename(folder).trim()
  if(!name||name.startsWith('.')||/^(sk-|ghp_|github_pat_)/i.test(name))return
  return {id:hash('workspace',folder).slice(0,24),name:[...name].slice(0,80).join('')}
}
export function record(platform,session,key,time,usage,route={},request=null) {
  const timestamp=Number.isFinite(new Date(time).getTime())&&time!=null?new Date(time).toISOString():null
  const counters=Object.fromEntries(fields.map(k=>[k,num(usage[k])]))
  return {schemaVersion:1,recordId:hash(platform,session,key),platform,
    sessionId:hash(platform,session),requestId:request?hash(platform,request):null,
    provider:typeof route.provider==='string'?route.provider:null,
    model:typeof route.model==='string'?route.model:null,timestamp,...counters,
    estimatedCost:null,actualCost:null,currency:null,subscriptionQuota:null,
    dataSource:platform==='Grok'?'usage.json.turns.modelUsage':platform==='MiniMax'?'local_runtime_token_usage':platform==='DSH'?'session.v4':'rollout.token_count',
    accuracy:fields.some(k=>counters[k]!=null)?'measured':'unknown'}
}
export function summarize(rows) {
  const times=rows.map(r=>r.timestamp).filter(Boolean).sort()
  const totals={},missing={}
  for(const k of [...fields,'estimatedCost']){
    const a=rows.map(r=>r[k]).filter(Number.isFinite)
    totals[k]=a.length?a.reduce((x,y)=>x+y):null
    missing[k]=rows.length-a.length
  }
  const currencies = new Set(rows.filter(r => Number.isFinite(r.estimatedCost)).map(r => r.currency))
  const estimatedCurrency = currencies.size === 1 ? [...currencies][0] : null
  if (!estimatedCurrency) totals.estimatedCost = null
  else totals.estimatedCost = +totals.estimatedCost.toFixed(9)
  const daily={}
  for(const r of rows)if(r.timestamp&&r.totalTokens!=null){
    const day=new Date(Date.parse(r.timestamp)+28800000).toISOString().slice(0,10)
    daily[day]=(daily[day]??0)+r.totalTokens
  }
  return {samples:rows.length,sessions:new Set(rows.map(r=>r.sessionId)).size,
    first:times[0]??null,last:times.at(-1)??null,totals,missing,
    missingRoute:rows.filter(r=>!r.model||!r.provider).length,
    missingTime:rows.length-times.length,actualCost:null,subscriptionQuota:null,
    estimatedCurrency,daily}
}
export function bump(obj,key,n=1){obj[key]=(obj[key]??0)+n}
export function* files(dir,pattern,stats,depth=0) {
  if(depth>12){bump(stats,'depthLimit');return}
  try{
    if(fs.lstatSync(dir).isSymbolicLink()){bump(stats,'symlinksSkipped');return}
    for(const f of fs.readdirSync(dir,{withFileTypes:true})){
      const path=join(dir,f.name)
      if(f.isDirectory()) yield* files(path,pattern,stats,depth+1)
      else if(f.isFile()&&pattern.test(f.name))yield path
    }
  }catch(e){bump(stats,e.code==='ENOENT'?'absent':'inaccessible')}
}
export function read(path,max=32*1024*1024){
  const fd=fs.openSync(path,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW)
  try{
    const s=fs.fstatSync(fd)
    if(!s.isFile()||s.size>max)throw Error('size')
    return fs.readFileSync(fd)
  }finally{fs.closeSync(fd)}
}
export function version(path){
  try{const v=JSON.parse(read(path)).version
    if(typeof v==='string'&&/^\d+\.\d+\.\d+([-\.\d]|alpha|rc|beta)*$/.test(v))return v
  }catch{}
  return null
}

// Opening even a read-only SQLite connection can create a -shm file. Copy the
// database and WAL together into a private directory, never the live -shm index.
export function fileStamp(path) {
  const info = fs.lstatSync(path, {bigint:true, throwIfNoEntry:false})
  if (!info) return null
  if (!info.isFile()) throw Error('Expected a regular file')
  return [info.dev, info.ino, info.size, info.mtimeNs, info.ctimeNs].join('/')
}

export function snapshotStamp(path) {
  const main = fileStamp(path)
  if (!main) throw Object.assign(Error('Missing SQLite database'), {code:'ENOENT'})
  const name=path+'-journal'
  const journal = fs.lstatSync(name,{throwIfNoEntry:false,bigint:true})
  if (journal && !journal.isFile()) return null
  const stamp=journal?[journal.dev,journal.ino,journal.size,journal.mtimeNs,journal.ctimeNs].join('/'):null
  if (journal?.size) {
    // In PERSIST mode SQLite invalidates a committed journal by zeroing
    // the full header. Checking just the magic bytes can admit a live writer.
    if (journal.size<28) return null
    let fd
    try {
      fd=fs.openSync(name,fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW)
      const header=Buffer.alloc(28)
      if (fs.readSync(fd,header,0,28,0)!==28 || header.some(b=>b!==0)) return null
    } catch { return null }
    finally { if (fd!=null) fs.closeSync(fd) }
  }
  if (stamp!==fileStamp(name)) return null
  return {main, wal:fileStamp(path+'-wal'),journal:stamp}
}

export function withReadOnlySnapshot(path, callback) {
  const flags = fs.constants.COPYFILE_FICLONE | fs.constants.COPYFILE_EXCL
  for (let attempt=0; attempt<3; attempt++) {
    const before = snapshotStamp(path)
    if (!before) continue
    const dir = fs.mkdtempSync(join(tmpdir(), 'Readout-SQLite-'))
    try {
      const copy = join(dir,'usage.sqlite')
      try {
        fs.copyFileSync(path,copy,flags)
        if (before.wal) fs.copyFileSync(path+'-wal',copy+'-wal',flags)
      } catch (e) {
        if (e.code==='ENOENT') continue // WAL rotated during copy
        throw e
      }
      const after = snapshotStamp(path)
      if (!after || after.main!==before.main || after.wal!==before.wal || after.journal!==before.journal) continue
      const walSize = before.wal ? fs.statSync(copy+'-wal').size : 0
      const db = new DatabaseSync(copy, {readOnly:true,timeout:500})
      try {
        db.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY')
        // SQLite silently ignores a truncated final frame. A synced copy may
        // still be arriving, so never pass off a partial tail as current data.
        if (walSize) {
          const page = db.prepare('PRAGMA page_size').get().page_size
          if (walSize<32 || (walSize-32)%(24+page)!==0) continue
        }
        return callback(db)
      } finally {
        db.close()
      }
    } finally {
      fs.rmSync(dir,{recursive:true, force:true})
    }
  }
  throw Object.assign(Error('No consistent SQLite snapshot'), {code:'UNSTABLE_SNAPSHOT'})
}
