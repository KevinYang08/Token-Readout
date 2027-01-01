import fs from 'node:fs'
import {basename,join} from 'node:path'
import {zstdDecompressSync} from 'node:zlib'
import {record,fields,files,num,bump,summarize,hash,withReadOnlySnapshot,read,fileStamp,projectHint} from '../../Core/index.mjs'

const names=['input_tokens','output_tokens','cached_input_tokens','cache_write_input_tokens','reasoning_output_tokens','total_tokens']
const counts=u=>names.map(k=>num(u?.[k]))
export function parser(){
  return {stats:{},rows:[],prev:null,seen:new Set(),live:true,route:{},id:null,
    epoch:0,ledger:new Map(),responses:new Map(),pending:null,turn:null,child:false,
    tools:new Set(),settlement:null}
}
function quotaSnapshot(limits, timestamp) {
  if (!limits || (limits.limit_id ?? 'codex') !== 'codex') return
  const observedAt = Date.parse(timestamp)
  if (!Number.isFinite(observedAt)) return
  const windows = []
  for (const window of [limits.primary, limits.secondary]) {
    if (!window) continue
    const {used_percent: used, window_minutes: minutes, resets_at: reset} = window
    if (!Number.isFinite(used) || used < 0 || !num(minutes) || !num(reset)) continue
    windows.push({minutes, remaining: Math.max(0, 100 - used), reset})
  }
  if (windows.length) return {observedAt, windows}
}

const usageOf=v=>Object.fromEntries(fields.map((k,i)=>[k,v[i]]))
const valid=v=>v[5]!=null && v.every(x=>x==null||num(x)!=null) &&
  (v[0]??0)+(v[1]??0)<=v[5] && (v[0]==null || v[1]==null || v[0]+v[1]===v[5]) &&
  (v[0]==null || (v[2]??0)+(v[3]??0)<=v[0]) && (v[1]==null || (v[4]??0)<=v[1])
const difference=(a,b)=>a.map((x,i)=>x==null||b[i]==null?null:x-b[i])
function edge(s,type){
  if(s.pending && type==='compacted')s.pending.compacted=true
  s.pending=null
}

// A response can launch several tools. Codex writes its usage before waiting
// for the results, but can defer token_count until the last one arrives.
function trackTool(s,p,timestamp){
  if(!s.live||!s.id||typeof p.call_id!=='string'||!p.call_id)return
  const kind=/^(function_call|custom_tool_call)(_output)?$/.exec(p.type)
  if(!kind)return
  const key=hash(kind[1],p.call_id)
  if(!kind[2])s.tools.add(key)
  else{
    s.tools.delete(key)
    const tail=s.settlement
    if(tail?.open.delete(key)&&!tail.open.size)tail.ended=Date.parse(timestamp)
  }
}

export function accept(s,a){
  edge(s,a?.type)
  const p=a?.payload,stats=s.stats
  if(!p)return
  if(a.type==='session_meta'){
    if(s.id){bump(stats,'replayedHeaders');return}
    if(typeof p.id!=='string'||!p.id){bump(stats,'invalidHeader');return}
    s.id=p.id
    s.project=projectHint(p.cwd)
    const parent=p.parent_thread_id??p.source?.subagent?.thread_spawn?.parent_thread_id
    if(typeof parent==='string'&&parent&&parent!==s.id)s.parent=parent
    s.route.provider=p.model_provider
    if(!/^0\.(16[79]|17[6-9]|180)\./.test(p.cli_version??''))bump(stats,'unverifiedVersion')
    if(p.forked_from_id||p.parent_thread_id||p.source?.subagent?.thread_spawn){
      s.child=true
      s.live=false
      const stamp=Date.parse(p.timestamp)
      const outer=Date.parse(a.timestamp)
      // A paginated fork may start with the parent's cumulative counters,
      // without replaying a single token_count before the first local task.
      const ordinal=num(p.forked_from_ordinal_exclusive)
      if(p.history_mode==='paginated'&&typeof p.forked_from_id==='string'&&p.forked_from_id&&
         p.forked_from_id!==s.id&&p.history_base?.thread_id===p.forked_from_id&&
         ordinal>0&&p.history_base.end_ordinal_exclusive===ordinal&&Number.isFinite(stamp)){
        s.fork={id:p.forked_from_id,at:stamp}
      }
      if(!Number.isFinite(stamp))bump(stats,'invalidChildTime')
      s.gate=Math.floor((Number.isFinite(stamp)?stamp:Number.isFinite(outer)?outer:0)/1000)
      bump(stats,'children')
    }else if(p.history_mode==='paginated'&&p.history_base){
      const base=p.history_base
      s.paginated=!!num(base.end_ordinal_exclusive)&&(!base.thread_id||base.thread_id===p.id)
      if(!s.paginated)bump(stats,'invalidHistoryBase')
      else {
        s.historyEnd=base.end_ordinal_exclusive
        s.historyBytes=base.end_byte_offset
      }
    }
    return
  }
  if(a.type==='response_item')return trackTool(s,p,a.timestamp)
  if(a.type==='turn_context'){
    s.route.model=p.model
    if(p.turn_id&&s.turn&&p.turn_id!==s.turn){s.tools.clear();s.settlement=null}
    if(p.turn_id)s.turn=p.turn_id
    return
  }
  // Most usage records mirror token_count. Keep only two cumulative snapshots
  // to check for an interrupted final write, never message or tool contents.
  if(a.type==='token_usage_record'){
    if(!s.id){bump(stats,'noSession');return}
    if(!s.live){bump(stats,'replayExcluded');return}
    const open=s.tools
    s.tools=new Set()
    s.settlement=null
    const v=counts(p.usage)
    if((p.thread_id&&p.thread_id!==s.id)||!valid(v)){bump(stats,'invalidUsage');return}
    if(!v[5])return
    const id=p.response_id || [p.turn_id,p.thread_token_usage?.total_tokens,a.timestamp,v]
    const row=record('Codex',s.id,['usage',id],a.timestamp,usageOf(v),
      {model:p.model??s.route.model,provider:s.route.provider},p.response_id)
    row.dataSource='rollout.compaction'
    let item=s.ledger.get(row.recordId)
    if(!item){
      item={row,turn:p.turn_id??s.turn,compacted:false}
      if(!s.turn||item.turn===s.turn)s.settlement={item,open}
      s.ledger.set(row.recordId,item)
      s.priorUsage=s.lastUsage
      s.lastUsage=p.thread_id===s.id && typeof p.turn_id==='string' && p.turn_id &&
        typeof p.response_id==='string' && p.response_id ?
        {item,thread:counts(p.thread_token_usage),turn:counts(p.turn_token_usage)} : null
    }else{
      s.lastUsage=null
      if(item.row.totalTokens!==row.totalTokens){bump(stats,'conflictingRecord');return}
    }
    s.pending=item
    return
  }
  if(a.type!=='event_msg')return
  if(p.type==='task_started'){
    s.tools.clear()
    s.settlement=null
    s.turn=p.turn_id??null
    if(!s.live){
      const start=num(p.started_at)??Math.floor(Date.parse(a.timestamp)/1000)
      if(start>=s.gate)s.live=true
      else if(!Number.isFinite(start))bump(stats,'invalidChildTime')
    }
    return
  }
  if(['task_complete','task_aborted','turn_aborted'].includes(p.type)){
    if(p.turn_id&&s.turn&&p.turn_id!==s.turn)return
    s.tools.clear()
    const tail=s.settlement
    if(tail&&tail.ended==null&&(!p.turn_id||p.turn_id===tail.item.turn)){
      tail.open.clear()
      tail.ended=Date.parse(a.timestamp)
    }
    return
  }
  if(p.type!=='token_count')return
  bump(stats,'tokenEvents')
  if(!s.id){bump(stats,'noSession');return}
  if(s.live&&p.rate_limits){
    const snapshot=quotaSnapshot(p.rate_limits,a.timestamp)
    if(snapshot&&(!s.quota||snapshot.observedAt>s.quota.observedAt))s.quota=snapshot
  }
  if(!p.info){
    const quotaOnly = p.info==null && quotaSnapshot(p.rate_limits,a.timestamp)
    bump(stats,quotaOnly?'quotaOnly':'noInfo');return
  }
  s.tools.clear()
  const t=counts(p.info.total_token_usage),l=counts(p.info.last_token_usage)
  // A copied response may rewind the cumulative counter. Resolve it before
  // changing either the previous counter or the reset epoch. Anonymous calls
  // with identical sizes are not sufficient evidence of a replay.
  const response=p.response_id??p.request_id
  const stamp=Date.parse(a.timestamp)
  const identity=typeof response==='string'&&response ? hash('Codex',response) :
    num(a.ordinal)!=null&&Number.isFinite(stamp)?hash('event',a.ordinal,stamp):null
  if(identity&&s.responses.has(identity)){
    const old=s.responses.get(identity)
    bump(stats,old===hash(t,l)?'duplicateEvent':'conflictingRecord')
    return
  }
  let prev=s.prev
  const priorStamp=s.counterStamp,priorModel=s.counterModel
  const total=t[5]
  if(total!==null){s.prev=t;s.counterStamp=stamp;s.counterModel=s.route.model}
  if(!s.live){bump(stats,'replayExcluded');return}
  if(total!=null&&prev){
    if(total===prev[5]){bump(stats,'unchanged');return}
    if(total<prev[5]){
      bump(stats,'resetBaseline')
      s.epoch++
      prev=null
      if(total===0)return
    }
  }
  let v=l,delta=false
  if(l[5]==null&&total!=null&&prev&&l.every(x=>x===null)){
    v=difference(t,prev)
    delta=true
    bump(stats,'deltaWindows')
  }
  if(v[5]==null){bump(stats,'incompleteUsage');return}
  if(!valid(v)||(total!=null&&v[5]>total)){bump(stats,'invalidUsage');return}
  if(total==null)bump(stats,'noCumulative')
  else if(total-(prev?.[5]??0)!==v[5]){
    const base=difference(t,v)
    if(s.paginated&&!s.epoch&&!prev&&!s.rows.length&&valid(base)){
      // Only an earlier log can attribute this prefix to specific requests.
      s.historyBase=base
    }else if(s.fork&&!s.epoch&&!prev&&!s.rows.length&&v[5]>0&&valid(base)&&base.every(x=>x!=null)){
      // Verify against the named parent after all files have been read.
      // Never add the inherited counters to the fork's own usage.
      s.forkBase=base
    }else bump(stats,'cumulativeGap')
  }
  if(!v[5]){bump(stats,'emptyUsage');return}
  const key=total==null?[a.timestamp,v,identity]:['counter',total]
  const r=record('Codex',s.id,s.epoch?[s.epoch,key]:key,a.timestamp,usageOf(v),s.route,p.response_id??p.request_id)
  if(delta){
    r.dataSource='rollout.cumulative_delta'
    // The difference could cover many requests on either side of midnight.
    // Do not place it in a report unless the entire span fits one hourly bin.
    if(!Number.isFinite(priorStamp)||priorStamp>stamp||Math.floor(priorStamp/3600000)!==Math.floor(stamp/3600000)){
      r.timestamp=null
    }
    if(priorModel!==r.model)r.model=null
  }
  // A cumulative delta may span multiple requests.
  else if(num(p.info.model_context_window)&&v[0]!=null&&v[0]<=p.info.model_context_window)
    r.contextWindow=p.info.model_context_window
  if(s.seen.has(r.recordId)){bump(stats,'duplicateEvent');return}
  s.seen.add(r.recordId)
  if(identity)s.responses.set(identity,hash(t,l))
  s.rows.push(r)
  s.extra??=new Map()
  s.extra.set(r.recordId,{turn:p.turn_id??s.turn,end:total,epoch:s.epoch,cumulative:t})
}

// A .jsonl.zst may extend past the page boundary. Keep only the original
// requests before that boundary, never archived quota or conversation text.
function decodePrefix(compressed,page){
  const data=zstdDecompressSync(compressed,{maxOutputLength:128<<20})
  const s=parser()
  let start=0
  for(let i=0;i<page.historyEnd;i++){
    const end=data.indexOf(10,start)
    if(end<0)return null
    const line=data.subarray(start,end)
    start=end+1
    const head=line.subarray(0,512).toString()
    const type=head.match(/"type"\s*:\s*"([^"]+)"/)?.[1]
    const ordinal=head.match(/"ordinal"\s*:\s*(\d+)\s*[,}]/)?.[1]
    if(Number(ordinal)!==i||!type||(i===0&&type!=='session_meta'))return null
    if(type!=='session_meta'&&type!=='turn_context'&&
       !(type==='event_msg'&&/"(token_count|task_started)"/.test(head)))continue
    if(line.length>(8<<20))return null
    const event=JSON.parse(line)
    if(event.ordinal!==i)return null
    if(event.type==='event_msg'&&event.payload?.type==='task_started')s.route.model=null
    accept(s,event)
    if(s.id!==page.id||s.child||s.paginated||s.epoch||s.stats.replayedHeaders)return null
  }
  if(page.historyBytes!=null&&start!==page.historyBytes)return null
  if(!s.prev||s.stats.cumulativeGap||s.stats.invalidUsage||s.stats.incompleteUsage)return null
  const sums=fields.map(()=>0)
  const entries=[]
  for(const row of s.rows){
    if(!row.model||!row.timestamp||row.dataSource!=='rollout.token_count')return null
    const {turn,cumulative}=s.extra.get(row.recordId)
    for(const [i,key] of fields.entries()){
      if(row[key]==null)return null
      sums[i]+=row[key]
      if(cumulative[i]!==sums[i])return null
    }
    entries.push({row,turn})
  }
  if(!sums.every((n,i)=>n===page.historyBase[i]&&n===s.prev[i]))return null
  return entries
}

// Never add standalone archives to the total. Replace exactly the remainder
// after removing requests already recovered from plain JSONL copies.
function missingPrefix(entries,rows,prefix){
  let rest=prefix
  const missing=[]
  for(const item of entries){
    const {row}=item,old=rows.get(row.recordId)?.row
    if(old){
      if(fields.some(k=>old[k]!==row[k])||(old.model&&old.model!==row.model))return null
      continue
    }
    rest=difference(rest,fields.map(k=>row[k]))
    missing.push(item)
  }
  return rest.every(n=>n===0)?missing:null
}

// A difference of two cumulative readings spans [start,end). Other files
// may contain specific calls inside that span or an overlapping difference.
// Sweep boundaries per reset epoch, keeping every verified call first, and
// emit only uncovered slices. Never mutate the incremental parser cache.
function fillGaps(rows,windows,stats){
  if(!windows.length)return
  const epochs=new Map(windows.map(w=>[w.epoch,[]]))
  for(const item of rows.values()){
    if(item.end!=null)epochs.get(item.epoch)?.push(item)
  }
  for(const item of windows)epochs.get(item.epoch).push(item)
  for(const spans of epochs.values()){
    const boundaries=new Map()
    function at(n){
      if(!boundaries.has(n))boundaries.set(n,{starts:[],vector:null})
      return boundaries.get(n)
    }
    function anchor(n,vector){
      const point=at(n)
      if(!point.vector){point.vector=vector;return}
      point.vector=point.vector.map((v,i)=>{
        if(v!=null&&vector[i]!=null&&v!==vector[i]){
          if(!point.conflict)bump(stats,'conflictingRecord')
          point.conflict=true
        }
        return v??vector[i]
      })
    }
    for(const item of spans){
      const start=item.end-item.row.totalTokens
      at(start).starts.push(item)
      anchor(start,difference(item.cumulative,fields.map(k=>item.row[k])))
      anchor(item.end,item.cumulative)
    }
    const keys=[...boundaries.keys()].sort((a,b)=>a-b)
    let through=0,window
    for(let i=0;i<keys.length-1;i++){
      const start=keys[i],end=keys[i+1],a=at(start),b=at(end)
      for(const item of a.starts){
        if(item.row.dataSource!=='rollout.cumulative_delta'){through=Math.max(through,item.end);continue}
        if(!window||item.end>window.end||
           (item.end===window.end&&String(item.row.timestamp)<String(window.row.timestamp)))window=item
      }
      if(!window||window.end<end||through>start)continue
      const final=end===window.end
      const v=difference(b.vector,a.vector)
      const counters=valid(v)&&!a.conflict&&!b.conflict?v:[null,null,null,null,null,end-start]
      const row={...window.row,...usageOf(counters)}
      if(!final){
        // A hole before a known call has no verified time, model or ID.
        row.recordId=hash(window.row.recordId,start,end)
        row.timestamp=null
        row.model=null
        row.requestId=null
      }
      rows.set(row.recordId,{...window,row,end,cumulative:b.vector})
      bump(stats,'inferredTokens',row.totalTokens)
    }
  }
}

// A session may end after a measured response but before its token_count.
// Only accept the final usage, anchored to the previous settled call, at
// EOF or after its tools have explicitly returned or terminated.
// Both cumulative deltas must reproduce all six reported fields. Re-evaluate
// on every scan so a late count or compaction replaces this fallback.
function recoveryBlocker(group,item,unmatched,compactions){
  if(group.length!==1)return 'copies'
  if(unmatched.length!==1)return 'multiple'
  const s=group[0],a=s.priorUsage,b=s.lastUsage,last=s.rows.at(-1)
  const ended=s.settlement?.item===item&&Number.isFinite(s.settlement.ended)
  if(s.size!==s.offset)return 'writing'
  if(!ended&&s.pending!==item)return 'notFinal'
  if(s.child||s.paginated)return 'history'
  if(s.epoch||s.stats.cumulativeGap||s.stats.invalidUsage||s.stats.conflictingRecord||
     s.stats.malformed||s.stats.replayedHeaders)return 'discontinuous'
  if(!a||!b||b.item!==item||!last||!s.prev||a.item.compacted||a.item.turn!==item.turn||
     a.item.turn!==s.extra.get(last.recordId)?.turn||
     (last.requestId&&last.requestId!==a.item.row.requestId))return 'baseline'
  if(!(Date.parse(a.item.row.timestamp)<=s.counterStamp&&s.counterStamp<=Date.parse(item.row.timestamp)))return 'sequence'
  if(![a.turn,b.turn,a.thread,b.thread].every(v=>valid(v)&&v.every(Number.isSafeInteger)))return 'counters'
  const agrees=fields.every((k,i)=>{
    const n=item.row[k]
    if(n==null||last[k]==null||last[k]!==a.item.row[k]||
       b.thread[i]-a.thread[i]!==n||b.turn[i]-a.turn[i]!==n||
       a.turn[i]<last[k]||a.turn[i]>a.thread[i])return false
    const measured=s.rows.reduce((sum,r)=>sum+(r[k]??NaN),0)
    const compressed=compactions.reduce((sum,r)=>sum+(r[k]??NaN),0)
    return s.prev[i]===measured && a.thread[i]===measured+compressed
  })
  return agrees?null:'difference'
}

// Resolve copies across devices and archives before recovering anything.
// Consuming each usage once also handles multiple equal-sized calls.
function reconcile(id,group,stats,unique,restore,onUnmatched){
  const rows=new Map(), ledger=new Map(), windows=[]
  let page,child=false
  for(const s of group){
    child ||= s.child
    if(s.historyBase&&(!page||s.historyBase[5]>page.historyBase[5]))page=s
    for(const row of s.rows){
      const item={row,...s.extra.get(row.recordId)}
      if(row.dataSource==='rollout.cumulative_delta'){windows.push(item);continue}
      const old=rows.get(row.recordId)
      if(old){
        if(fields.some(k=>old.row[k]!=null&&row[k]!=null&&old.row[k]!==row[k])||
           (row.requestId&&old.row.requestId&&row.requestId!==old.row.requestId))bump(stats,'conflictingRecord')
        else bump(stats,'duplicateAcrossFiles')
        if(row.totalTokens>old.row.totalTokens||
           (row.totalTokens===old.row.totalTokens&&row.requestId&&!old.row.requestId))rows.set(row.recordId,item)
      }else rows.set(row.recordId,item)
    }
    for(const [key,item] of s.ledger){
      const old=ledger.get(key)
      if(old&&old.row.totalTokens!==item.row.totalTokens)bump(stats,'conflictingRecord')
      else if(!old||item.compacted)ledger.set(key,item)
    }
  }
  fillGaps(rows,windows,stats)
  const byTotal=new Map(),byID=new Map()
  let prefix=page?.historyBase
  const maxBase=prefix?.[5]
  let measured=0
  function creditUsage({row,turn}){
    unique.set(row.recordId,row)
    measured+=row.totalTokens
    if(!byTotal.has(row.totalTokens))byTotal.set(row.totalTokens,[])
    const credit={row,turn}
    byTotal.get(row.totalTokens).push(credit)
    if(row.requestId)byID.set(row.requestId,credit)
  }
  for(const item of rows.values()){
    creditUsage(item)
    const {row,end,epoch}=item
    // A second log may restore some/all of the previously missing prefix.
    if(prefix&&!epoch){
      if(end==null || (end>maxBase && end-row.totalTokens<maxBase)){
        prefix=null
        bump(stats,'ambiguousHistory')
      }else if(end<=maxBase)prefix=difference(prefix,fields.map(k=>row[k]))
    }
  }
  if(prefix&&prefix[5]!==0){
    if(!child&&valid(prefix)){
      const recovered=restore(page,rows,prefix)
      if(recovered){
        for(const item of recovered)creditUsage(item)
      }else{
        const row=record('Codex',id,'history_base',null,usageOf(prefix),{model:'分页历史'})
        row.dataSource='rollout.history_base'
        row.modelCalls=0
        unique.set(row.recordId,row)
        measured+=row.totalTokens
        bump(stats,'historyTokens',row.totalTokens)
        bump(stats,'historyPrefixes')
      }
    }else bump(stats,'ambiguousHistory')
  }
  let compressed=0,verified=0
  // Prefer explicit response links over matching anonymous equal vectors.
  const pool=[],unmatched=[],compactions=[]
  for(const item of ledger.values()){
    const match=byID.get(item.row.requestId)
    if(!match){pool.push(item);continue}
    match.used=true
    if(match.row.totalTokens!==item.row.totalTokens)bump(stats,'conflictingRecord')
  }
  for(const item of pool.sort((a,b)=>Number(a.compacted)-Number(b.compacted))){
    const {row,turn}=item
    const matches=byTotal.get(row.totalTokens)??[]
    const match=matches.find(m=>!m.used&&(!m.row.requestId||!row.requestId||m.row.requestId===row.requestId)&&
      (!m.turn||!turn||m.turn===turn)&&
      fields.every(k=>m.row[k]==null||row[k]==null||m.row[k]===row[k]))
    if(match){match.used=true;continue}
    if(!item.compacted){unmatched.push(item);continue}
    unique.set(row.recordId,row)
    compactions.push(row)
    compressed+=row.totalTokens
    bump(stats,'compactions')
    bump(stats,'compactionTokens',row.totalTokens)
  }
  for(const item of unmatched){
    const {row}=item
    const settlement=group.length===1&&group[0].settlement?.item===item ? group[0].settlement : null
    const waiting=!!settlement?.open.size
    const age=Date.now()-Math.max(Date.parse(row.timestamp),settlement?.ended??0)
    const pending=waiting||age>=0&&age<120000
    if(!pending){
      const blocker=age>=120000?recoveryBlocker(group,item,unmatched,compactions):'sequence'
      if(!blocker){
        unique.set(row.recordId,{...row,dataSource:'rollout.verified_tail'})
        verified=row.totalTokens
        bump(stats,'verifiedTailTokens',verified)
        continue
      }
      onUnmatched?.(row,blocker)
    }
    bump(stats,'unpairedUsage')
    bump(stats,'unpairedTokens',row.totalTokens)
    if(pending){
      bump(stats,'awaitingSettlement')
      bump(stats,'awaitingTokens',row.totalTokens)
      if(waiting){
        bump(stats,'waitingToolRecords')
        bump(stats,'waitingToolTokens',row.totalTokens)
        onUnmatched?.(row,'tool')
      }
    }
  }
  return {measured,compressed,verified,child}
}

// The thread index can include inherited and remote usage. Never add it
// directly to totals; report only aggregate coverage, never titles or paths.
function compareState(root,totals,stats,onName){
  const path=join(root,'state_5.sqlite')
  try{
    const file=fs.lstatSync(path,{throwIfNoEntry:false})
    if(!file)return
    if(!file.isFile())throw Error('unsupported')
    const result=withReadOnlySnapshot(path,db=>{
      let missing=0,different=0
      const query=db.prepare('SELECT id, tokens_used FROM threads WHERE tokens_used > 0')
      for(const {id,tokens_used:tokens} of query.iterate()){
        const entry=totals.get(id)
        if(!entry)missing++
        else if(!entry.child && ![entry.measured,entry.measured+entry.compressed]
          .some(n=>tokens===n||tokens===n+entry.verified))different++
      }
      // Only use the display name. Legacy "title" can contain the entire first prompt.
      if(onName && db.prepare("SELECT 1 FROM pragma_table_info('threads') WHERE name='name'").get()){
        for(const {id,name} of db.prepare("SELECT id,name FROM threads WHERE name IS NOT NULL").iterate()){
          if(totals.has(id))onName(id,name)
        }
      }
      return {missing,different}
    })
    if(result.missing)bump(stats,'indexOnlyThreads',result.missing)
    if(result.different)bump(stats,'indexMismatch',result.different)
  }catch{bump(stats,'indexUnavailable')}
}
// Keep only parsed counters, the byte boundary after a newline and a short boundary digest.
function boundary(fd,offset){
  const len=Math.min(256,offset),buf=Buffer.alloc(len)
  if(len)fs.readSync(fd,buf,0,len,offset-len)
  return hash(buf)
}
function update(path,cache,next,stats,local){
  const fd=fs.openSync(path,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW)
  try{
    const st=fs.fstatSync(fd)
    if(!st.isFile())return
    const key=st.dev+'-'+st.ino
    if(next.has(key))return
    let s=cache.get(key)
    if(s)s.local=local
    if(s&&st.size===s.size&&st.mtimeMs===s.mtime&&st.ctimeMs===s.ctime){next.set(key,s);return}
    if(!s||st.size<=s.size||boundary(fd,s.offset)!==s.mark)s={...parser(),offset:0,local}
    else bump(stats,'incrementalFiles')
    cache.delete(key)
    const block=Buffer.alloc(256*1024)
    let pos=s.offset,tail=Buffer.alloc(0),skip=false
    while(pos<st.size){
      const n=fs.readSync(fd,block,0,Math.min(block.length,st.size-pos),pos)
      if(!n)throw Error()
      let from=0
      while(from<n){
        const end=block.indexOf(10,from),complete=end>=0&&end<n
        const piece=block.subarray(from,complete?end:n)
        if(!skip){
          if(tail.length+piece.length>8*1024*1024){
            skip=true
            const type=tail.subarray(0,512).toString().match(/"type"\s*:\s*"([^"]+)"/)?.[1]
            edge(s,type)
            bump(s.stats,['compacted','response_item'].includes(type)?'oversizeNonUsage':'oversizeLine')
          }
          else tail=tail.length ? Buffer.concat([tail,piece]) : piece
        }
        if(!complete)break
        if(!skip&&tail.length){
          const prefix=tail.subarray(0,512).toString()
          const type=prefix.match(/"type"\s*:\s*"([^"]+)"/)?.[1]
          if(['session_meta','turn_context','token_usage_record'].includes(type)||
             (type==='response_item'&&/"type"\s*:\s*"(function_call|custom_tool_call)(_output)?"/.test(prefix))||
             (type==='event_msg'&&(/"(token_count|task_started|task_complete|task_aborted|turn_aborted)"/.test(prefix)||!prefix.includes('"payload"')))){
            try{accept(s,JSON.parse(tail))}catch{edge(s,null);bump(s.stats,'malformed')}
          }else{
            edge(s,type)
            if(!type)bump(s.stats,'unknownLine')
          }
        }
        tail=Buffer.alloc(0);skip=false;from=end+1;s.offset=pos+from
      }
      // A slice referencing the reusable block must not survive the next read.
      if(tail.length && tail.buffer===block.buffer)tail=Buffer.from(tail)
      pos+=n
    }
    s.mark=boundary(fd,s.offset);s.size=st.size;s.mtime=st.mtimeMs;s.ctime=st.ctimeMs
    next.set(key,s)
  }finally{fs.closeSync(fd)}
}
// Re-evaluate on each scan: the parent may arrive later or be removed.
function verifiedForkBase(s,groups){
  return groups.get(s.fork.id)?.some(parent=>parent.rows.some(row=>{
    const event=parent.extra.get(row.recordId)
    return event.end===s.forkBase[5]&&Date.parse(row.timestamp)<=s.fork.at&&
      s.forkBase.every((value,index)=>value===event.cumulative[index])
  }))
}

export function createScanner(){
  let cache=new Map(),pageCache=new Map()
  return function scan(roots,collect,options={},retry=true){
    const {checkState=false,onName,onParent,onProject,onUnmatched}=options
    const next=new Map(),stats={},unique=new Map(),dirs=[],groups=new Map()
    const archives=[],nextPages=new Map()
    for(const root of new Set(roots))for(const dir of ['sessions','archived_sessions']){
      const info={kind:dir,count:0}
      for(const path of files(join(root,dir),/\.jsonl(?:\.zst)?$/,info)){
        if(path.endsWith('.zst')){archives.push(path);continue}
        info.count++
        try{update(path,cache,next,stats,root===roots[0])}catch{bump(stats,'readFailed')}
      }
      dirs.push(info)
    }
    function restore(page,rows,prefix){
      if(page.historyBytes>(128<<20))return null
      for(const path of archives){
        if(!basename(path).includes(page.id))continue
        try{
          const stamp=fileStamp(path)
          if(!stamp)continue
          const key=JSON.stringify([path,stamp,page.id,page.historyEnd,page.historyBytes,page.historyBase])
          let entries=pageCache.get(key)
          if(entries===undefined){
            const compressed=read(path,64<<20)
            try{entries=decodePrefix(compressed,page)}catch{entries=null}
            if(fileStamp(path)!==stamp)continue
          }
          nextPages.set(key,entries)
          if(!entries)continue
          const missing=missingPrefix(entries,rows,prefix)
          if(missing)return missing
        }catch{ /* Missing or damaged archive: retain the measured baseline. */ }
      }
      return null
    }
    cache=next
    let quota
    for(const s of cache.values()){
      if (s.local && s.quota && (!quota || s.quota.observedAt > quota.observedAt)) quota = s.quota
      if(!s.id)bump(stats,'unsupportedFile')
      if(s.size>s.offset)bump(stats,'pendingTail')
      for(const [k,v] of Object.entries(s.stats))bump(stats,k,v)
      if(!s.id)continue
      if(!groups.has(s.id))groups.set(s.id,[])
      else bump(stats,'repeatedSessionFiles')
      groups.get(s.id).push(s)
    }
    const totals=new Map(),unmatched=[],names=[]
    const remember=onUnmatched?(row,reason)=>unmatched.push([row,reason]):null
    for(const [id,group] of groups){
      for(const s of group)if(s.forkBase){
        bump(stats,verifiedForkBase(s,groups)?'verifiedForkBase':'cumulativeGap')
      }
      totals.set(id,reconcile(id,group,stats,unique,restore,remember))
    }
    pageCache=nextPages
    if(checkState&&roots.length){
      compareState(roots[0],totals,stats,onName?(id,name)=>names.push([id,name]):null)
      // A tool can settle between reading its JSONL and taking the SQLite
      // snapshot. Re-read changed files once before publishing any callbacks.
      if(retry&&stats.indexMismatch)return scan(roots,collect,options,false)
    }
    for(const [row,reason] of unmatched)onUnmatched(row,reason)
    for(const [id,name] of names)onName(id,name)
    if(onProject||onParent)for(const [id,group] of groups){
      if(onProject){
        const projects=new Map(group.filter(s=>s.project).map(s=>[s.project.id,s.project]))
        if(projects.size===1)onProject(id,projects.values().next().value)
      }
      if(onParent){
        const parents=new Set(group.map(s=>s.parent).filter(Boolean))
        if(parents.size===1)onParent(id,parents.values().next().value)
      }
    }
    collect?.([...unique.values()], quota)
    return {format:'JSONL token_count + verified compaction',dirs,files:cache.size,stats,realtime:'append polling',
      accuracy:unique.size?'measured':'unknown',...summarize([...unique.values()])}
  }
}
