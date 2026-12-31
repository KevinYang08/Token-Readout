import {lstatSync} from 'node:fs'
import {zstdDecompressSync} from 'node:zlib'
import {join,basename,dirname} from 'node:path'
import {record,fields,read,num,files,bump,summarize,version,projectHint} from '../../Core/index.mjs'

export function decode(path){
  const data=zstdDecompressSync(read(path,128<<20),{maxOutputLength:256<<20})
  const [header,...events]=data.toString().trimEnd().split('\n').map(s=>JSON.parse(s))
  if(header.type!=='session'||header.version!==4||typeof header.id!=='string'||
    header.id!==basename(dirname(path))||typeof header.isSeeded!=='boolean')throw Error('unsupportedHeader')
  const cut=events.findLastIndex(e=>e.type==='session/end-seed'&&e.data?.inherited===true)
  if(header.isSeeded!==(cut>=0))throw Error('invalidSeed')
  if(events.some((e,i)=>e.seq!==i))throw Error('sequenceGap')
  return {header,events,cut:Math.max(0,cut)}
}

const summarySource='session.v4.compaction'
export function fold({header,events,cut},stats,price=()=>null){
  const rows=[],summaries=new Set()
  let previous,route
  for(const e of events){
    if(e.seq<cut){bump(stats,'inheritedEvents');continue}
    const d=e.data??{}
    if(e.type==='request/context'||e.type==='request/header'){
      const r=e.type==='request/context'?d:d.header?.config
      if(r?.model&&r.provider)route={model:r.model,provider:r.provider}
    }
    const same=previous&&d.turn!=null&&d.step!=null&&previous.turn===d.turn&&previous.step===d.step
    if(e.type==='llm/retry-started'){
      if(same)previous=null
      bump(stats,'retryBoundaries')
    }
    const summary=e.type==='compaction/summary'
    if(!summary&&!['assistant/attempt','assistant/message'].includes(e.type)){
      if(d.usage)bump(stats,'otherUsageExcluded')
      continue
    }
    const chunk=(e.type==='assistant/attempt'||d.usage==null)&&Array.isArray(d.stream)
      ?d.stream.findLast(x=>x?.type==='chunk'&&x.chunk?.type==='usage')?.chunk.usage
      :undefined
    const u=e.type==='assistant/attempt'?(chunk??d.usage):(d.usage??chunk)
    if(u==null && e.type==='assistant/attempt' && Array.isArray(d.stream)){
      bump(stats,'attemptWithoutCounters');continue
    }
    if(u==null && e.type==='assistant/message' && d.interrupted===true){
      bump(stats,'interruptedWithoutCounters');continue
    }
    if(!u||typeof u!=='object'){bump(stats,'withoutUsage');continue}
    if(fields.some(k=>u[k]!=null&&num(u[k])==null)){bump(stats,'invalidCounter');continue}
    const parts=['inputTokens','outputTokens','cacheReadTokens','cacheWriteTokens'].map(k=>num(u[k]))
    const sum=parts.reduce((a,b)=>a+b,0)
    const total=num(u.totalTokens)??(!parts.includes(null)?sum:null)
    if(!Number.isSafeInteger(sum)||(total!=null&&(sum>total||(!parts.includes(null)&&sum!==total)))||
       (u.reasoningTokens!=null&&u.outputTokens!=null&&u.reasoningTokens>u.outputTokens)){
      bump(stats,'inconsistentTotal')
      continue
    }
    const source=summary?{model:d.model??route?.model,provider:d.provider??route?.provider}:d.message?.source??route
    const r=record('DSH',header.id,e.seq,num(e.time),{...u,totalTokens:total},source)
    if(r.accuracy==='unknown'){bump(stats,'invalidUsage');continue}
    // All public rows (including those passed to price) use input inclusive of cache.
    r.inputTokens=total!=null&&r.outputTokens!=null?total-r.outputTokens:null
    r.estimatedCost=price(r)
    if(r.estimatedCost!=null)r.currency='CNY'
    if(summary){
      if(d.compactionId){
        if(summaries.has(d.compactionId)){bump(stats,'duplicateCompaction');continue}
        summaries.add(d.compactionId)
      }
      r.dataSource=summarySource
      bump(stats,'compactions')
      if(total!=null)bump(stats,'compactionTokens',total)
      rows.push(r)
      continue
    }
    // A summary may appear between an attempt and its final message.
    if(same){
      if(total==null&&rows[previous.index].totalTokens!=null){bump(stats,'incompleteUsage');continue}
      rows[previous.index]=r
      bump(stats,'replaced')
    }else{
      previous={turn:d.turn,step:d.step,index:rows.length}
      rows.push(r)
    }
  }
  return rows
}
// CNY per million tokens, https://api-docs.deepseek.com/zh-cn/quick_start/pricing/
const flash = {cacheRead: 0.04, input: 2, output: 8}
const peakPrices = new Map([
  ['deepseek-flash', flash],
  ['deepseek-v4-flash', flash],
  ['deepseek-v4-flash-vision-exp', flash],
  ['deepseek-v4-pro', {cacheRead: 0.30, input: 9, output: 27}]
])

export function deepSeekCostCNY(row, calendar) {
  const rates = peakPrices.get(row.model)
  if (!rates || !row.timestamp || row.provider !== 'deepseek-account') return null
  const {inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, totalTokens} = row
  if ([inputTokens, outputTokens, cacheReadTokens, totalTokens].some(x=>num(x)==null) || cacheWriteTokens !== 0 ||
      inputTokens + outputTokens !== totalTokens || cacheReadTokens > inputTokens) return null

  const local = new Date(Date.parse(row.timestamp) + 8 * 3600_000)
  const hour = local.getUTCHours()
  const weekday = local.getUTCDay() >= 1 && local.getUTCDay() <= 5
  const peakHours = (hour >= 9 && hour < 12) || (hour >= 14 && hour < 18)
  let peak = false
  if (weekday && peakHours) {
    if (!calendar?.coverage?.years?.includes(local.getUTCFullYear()) || !calendar.dates) return null
    peak = !calendar.dates[local.toISOString().slice(0, 10)]
  }
  const cost = (inputTokens-cacheReadTokens) * rates.input + outputTokens * rates.output + cacheReadTokens * rates.cacheRead
  return cost / (peak ? 1_000_000 : 2_000_000)
}

// Read only the holiday JSON literal, without running any plugin code.
function holidayCalendar(dir) {
  const source = read(join(dir, 'lib/host/holidays.js')).toString()
  return JSON.parse(source.split(' = ').slice(1).join(' = ').trim().replace(/;$/, ''))
}

// Prefer a valid stream, then the highest contiguous sequence and latest event.
function preferred(candidate,old){
  if(!candidate.rows.length||!old.rows.length)return candidate.rows.length>old.rows.length
  if(candidate.complete!==old.complete)return candidate.complete
  if(candidate.watermark!==old.watermark)return candidate.watermark>old.watermark
  if(candidate.lastTime!==old.lastTime)return candidate.lastTime>old.lastTime
  if(candidate.rows.length!==old.rows.length)return candidate.rows.length>old.rows.length
  return candidate.modified>old.modified
}

function readRoot(root,sessions,stats,price,cache,next,pricing,onName){
  if(lstatSync(root,{throwIfNoEntry:false})?.isSymbolicLink()){bump(stats,'inaccessible');return}
  for(const path of files(join(root,'sessions'),/^session\..*jsonl(\.zstd)?$/,stats)){
    if(basename(path)!=='session.v4.jsonl.zstd'){bump(stats,'unsupportedFormat');continue}
    try{
      const stat=lstatSync(path,{bigint:true})
      const stamp=[stat.dev,stat.ino,stat.size,stat.mtimeNs,stat.ctimeNs].join('/')
      let candidate=cache?.get(path)
      if(!candidate || candidate.stamp!==stamp || candidate.pricing!==pricing){
        const data=decode(path),local={}
        const rows=fold(data,local,price)
        const last=data.events.at(-1)
        const title=onName ? data.events.findLast(e=>e.seq>=data.cut&&e.type==='session/title')?.data?.title : undefined
        candidate={
          id:data.header.id,stamp,pricing,title,project:projectHint(data.header.cwd),rows,local,root,child:!!data.header.parentSession,seeded:data.header.isSeeded,
          complete:!local.invalidUsage&&!local.invalidCounter&&!local.inconsistentTotal&&rows.every(r=>r.totalTokens!=null&&r.timestamp),
          watermark:last?.seq??-1,lastTime:num(last?.time)??0,modified:Number(stat.mtimeNs)/1e6
        }
      }
      next?.set(path,candidate)
      const {id,rows}=candidate
      const old=sessions.get(id)
      if(old){
        bump(stats,'duplicateSession')
        if(old.rows.length!==rows.length||rows.some((r,i)=>r.recordId!==old.rows[i].recordId||
            r.timestamp!==old.rows[i].timestamp||r.model!==old.rows[i].model||fields.some(k=>r[k]!==old.rows[i][k])))bump(stats,'conflictingSession')
        if(!preferred(candidate,old))continue
      }
      sessions.set(id,candidate)
    }catch(e){bump(stats,['invalidSeed','unsupportedHeader','sequenceGap'].includes(e.message)?e.message:'unreadableOrIncomplete')}
  }
}

export function scan(root,usePlugin=true,collect,{cache,onName,onProject}={}){
  const roots=[...new Set(Array.isArray(root)?root:[root])]
  const stats={},rows=[],sessions=new Map()
  const comparison={matchedSessions:0,differentSessions:0,unavailable:0,probeSamples:0,cacheSamples:0,probeTotal:null,cacheTotal:null}
  const plugin=roots.length?join(roots[0],'profiles/desktop/node_modules/dsh-plugin-usage'):null
  const pluginVersion=usePlugin&&plugin?version(join(plugin,'package.json')):null
  let calendar
  if (pluginVersion === '0.7.4') {
    try { calendar = holidayCalendar(plugin) } catch { bump(stats, 'holidayCalendarUnavailable') }
  } else {
    bump(stats, usePlugin ? 'pluginAbsentOrUnverified' : 'pluginDisabled')
  }
  const price = usePlugin ? row => deepSeekCostCNY(row, calendar) : undefined
  // Retain folded counters only. Never cache the decoded transcript.
  const next=cache ? new Map() : null
  const pricing=cache ? JSON.stringify([!!usePlugin,calendar,!!onName]) : null
  for(const dir of roots){
    try{readRoot(dir,sessions,stats,price,cache,next,pricing,onName)}catch{bump(stats,'inaccessible')}
  }
  if(cache){
    cache.clear()
    for(const [path,entry] of next)cache.set(path,entry)
  }
  for(const [id,chosen] of sessions){
    onName?.(id,chosen.title)
    onProject?.(id,chosen.project)
    for(const [name,count] of Object.entries(chosen.local))bump(stats,name,count)
    for(const row of chosen.rows)rows.push(row)
    if(chosen.child)bump(stats,'children')
    if(chosen.seeded)bump(stats,'seeded')
    if(usePlugin!==true)continue
    try{
      // The plugin cache only covers assistant messages, not compaction calls.
      const list=chosen.rows.filter(r=>r.dataSource!==summarySource)
      const cache=JSON.parse(read(join(chosen.root,'cache/dsh-plugin-usage/fold',id+'.json')))
      if(String(cache.sig)!=='2'||!Array.isArray(cache.records)||cache.records.some(x=>x.session!==id||num(x.totalTokens)==null))throw Error()
      if(cache.watermark!==chosen.watermark)bump(stats,'cacheWatermarkMismatch')
      const ref=cache.records
      const same=list.length===ref.length&&list.every((r,i)=>r.timestamp===new Date(ref[i].time).toISOString()&&
        fields.every(k=>k==='inputTokens'?r[k]===ref[i].inputTokens+ref[i].cacheReadTokens+ref[i].cacheWriteTokens:
          r[k]===ref[i][k]||(r[k]===null&&ref[i][k]===0)))
      bump(comparison,same?'matchedSessions':'differentSessions')
      comparison.probeSamples+=list.length
      comparison.cacheSamples+=ref.length
      for(const [key,set] of [['probeTotal',list],['cacheTotal',ref]])for(const r of set)
        if(r.totalTokens!=null)bump(comparison,key,r.totalTokens)
    }catch{comparison.unavailable++}
  }
  collect?.(rows)
  return {format:'v4 JSONL/Zstd',pluginVersion,files:sessions.size,stats,comparison,
    realtime:'rescan persisted files',accuracy:rows.length?'measured':'unknown',...summarize(rows)}
}
