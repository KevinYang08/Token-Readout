import {scan} from './Adapters/DSH/index.mjs'
import {createScanner} from './Adapters/Codex/index.mjs'
import {scan as scanMiniMax} from './Adapters/MiniMax/index.mjs'
import {scan as scanGrok} from './Adapters/Grok/index.mjs'
import {hash,read} from './Core/index.mjs'
import {createInterface} from 'node:readline'
import {homedir} from 'node:os'
import {join} from 'node:path'

const home=homedir()
const roots={DSH:join(home,'.dsh'),Codex:process.env.CODEX_HOME||join(home,'.codex'),
  Grok:join(home,'.grok'),MiniMax:join(home,'.minimax')}
const day=offset=>new Date(Date.now()+28800000-offset*86400000).toISOString().slice(0,10)
const format=n=>n.toLocaleString('en-US')

// Account for all new scanner warnings by default. The exceptions below are
// expected bookkeeping, positive recovery counters or cost-only diagnostics.
const normal=new Set(['absent','unpairedTokens','tokenEvents','children','seeded','inheritedEvents','retryBoundaries','replaced',
  'compactions','compactionTokens','historyTokens','historyPrefixes','duplicateCompaction','duplicateRecord',
  'duplicateEvent','duplicateAcrossFiles','repeatedSessionFiles','duplicateSession','replayExcluded','replayedHeaders',
  'unchanged','emptyUsage','incrementalFiles','deltaWindows','oversizeNonUsage','pluginDisabled',
  'pluginAbsentOrUnverified','holidayCalendarUnavailable','cacheWatermarkMismatch'])
const labels={
  noInfo:'条计数事件没有用量字段',withoutUsage:'条对话事件没有用量字段',
  indexMismatch:'个会话的索引累计数与日志不一致。请在任务结束后核对并修复，仅凭索引无法补计。',
  indexUnavailable:'次本机索引核对失败',unpairedUsage:'条用量明细缺少对应计数，无法核实',
  invalidChildTime:'个子会话时间异常',invalidHistoryBase:'处历史分页信息异常',
  ambiguousHistory:'段历史与现有记录重叠，未补计',cumulativeGap:'处累计值跳变，差额未计入',
  resetBaseline:'处累计值重置，按可核实记录重新起算',noCumulative:'条记录缺少累计值',
  otherUsageExcluded:'条其他用量未计入',oversizeLine:'条记录过大',pendingTail:'份日志尚未写完',
  inaccessible:'处无法访问',unstableSnapshot:'次数据库快照不稳定',invalidSeed:'处继承信息异常',
  sequenceGap:'处事件序号不连续',invalidCounter:'条用量数值无效',invalidUsage:'条用量无效',
  incompleteUsage:'处用量不完整',inconsistentTotal:'处总量与分项冲突',conflictingSession:'个会话副本不同，已择一',
  conflictingRecord:'条副本记录冲突，未重复计入',malformed:'条记录损坏',noSession:'条记录缺少会话',
  invalidHeader:'个会话头无效',readFailed:'份文件读取失败',unreadableOrIncomplete:'份文件不完整',
  unsupportedFile:'份文件无法解析',unsupportedHeader:'个会话头不支持',unsupportedFormat:'份文件格式不支持',
  depthLimit:'处目录过深',symlinksSkipped:'个链接已跳过',unknownLine:'条记录无法识别',
  unverifiedVersion:'个会话来自未验证的版本',duplicateTurn:'个重复轮次已跳过'
}
const recoveryReasons={
  copies:'同一会话有多份日志，无法排除重复计数。',
  multiple:'这个会话有多条明细缺少计数，无法逐笔核实。',
  writing:'日志最后一行还没写完。',
  notFinal:'这条明细之后还有活动，无法用末尾累计值单独核实。',
  history:'该会话含分支或分页历史，无法排除继承的用量。',
  discontinuous:'日志存在重置、缺口或冲突，累计用量不连续。',
  baseline:'同一轮次缺少可核实的上一笔计数或完整的记录标识。',
  sequence:'明细与计数的时间顺序无法核实。',
  counters:'会话或轮次的累计用量字段不完整或无效。',
  difference:'会话、轮次的累计增量和用量明细未能完全对上。'
}
const scopeLabels={
  inferredTokens:'Token 来自累计差额，已扣除重复明细，调用次数未知',
  attemptWithoutCounters:'次尝试未返回用量，不单独计数',
  interruptedWithoutCounters:'条中断消息未返回用量，未计入',
  quotaOnly:'条事件仅更新额度，不计入调用',
  verifiedForkBase:'处分支起始用量已与原对话核对，不重复计入',
  indexOnlyThreads:'个线程仅有索引，缺少本机明细，未计入总量'
}
function diagnostics(r,issues,coverage){
  const stats={...r.stats}
  let unmatchedMessage
  if(stats.verifiedTailTokens){
    coverage.push('已补计 '+format(stats.verifiedTailTokens)+' Token。日志末尾缺少计数，会话和轮次的累计增量均与明细一致。')
    delete stats.verifiedTailTokens
  }
  if(stats.awaitingSettlement){
    stats.unpairedUsage-=stats.awaitingSettlement
    stats.unpairedTokens-=stats.awaitingTokens
    if(stats.waitingToolRecords){
      coverage.push(format(stats.waitingToolRecords)+' 条明细等待工具结果，'+format(stats.waitingToolTokens)+' Token 暂未计入')
      stats.awaitingSettlement-=stats.waitingToolRecords
      stats.awaitingTokens-=stats.waitingToolTokens
      delete stats.waitingToolRecords
      delete stats.waitingToolTokens
    }
    if(stats.awaitingSettlement)coverage.push(format(stats.awaitingSettlement)+' 条用量记录待匹配，'+format(stats.awaitingTokens)+' Token 暂未计入')
    delete stats.awaitingSettlement
    delete stats.awaitingTokens
  }
  for(const d of r.dirs??[])for(const [key,value] of Object.entries(d)){
    if(!['kind','count'].includes(key))stats[key]=(stats[key]??0)+value
  }
  for(const [key,n] of Object.entries(stats)){
    if(n&&Object.hasOwn(scopeLabels,key)){coverage.push(format(n)+" "+scopeLabels[key]);continue}
    if(n&&!normal.has(key)){
      const message=format(n)+' '+(labels[key]??'处其他异常')+
        (key==='unpairedUsage'?'（'+format(stats.unpairedTokens)+' Token 未计入）':'')
      if(key==='unpairedUsage')unmatchedMessage=message
      issues.push(message)
    }
  }
  if(r.missing.totalTokens)issues.push(format(r.missing.totalTokens)+' 条记录缺少总量')
  if(r.missingTime>(stats.historyPrefixes??0))issues.push('缺少日期的用量只计入「全部」')
  const incompleteRead=['inaccessible','readFailed','unreadableOrIncomplete','unstableSnapshot','indexUnavailable']
    .some(key=>stats[key]>0)
  return {message:unmatchedMessage,incompleteRead}
}
// Keep the previous aggregation for the personal build.
const detail = process.env.READOUT_USAGE_DETAILS === '1'
// OpenAI standard text list prices per million, USD, 30m cache writes.
// https://developers.openai.com/api/docs/pricing/ (2026-12-26)
const standard = new Map([
  ['gpt-6.3-astra', [8,40,0.40,10]], ['gpt-6.2-sol',[2,10,0.10,2.50]],
  ['gpt-6.1-terra',[1,5,0.05,1.25]], ['gpt-6-luna',[0.10,0.50,0.01,0.125]]
])
function listPrice(r) {
  const rate=standard.get(r.model)
  if(!rate||r.platform!=='Codex'||!['rollout.token_count','rollout.compaction','rollout.verified_tail'].includes(r.dataSource))return null
  const {inputTokens:i,outputTokens:o,cacheReadTokens:c,cacheWriteTokens:w}=r
  if(i==null||o==null||c==null||i<c+(w??0)||i+o!==r.totalTokens)return null
  const long=i>272000
  const prompt=(i-c-(w??0))*rate[0]+c*rate[2]+(w??0)*rate[3]
  return (prompt*(long?2:1)+o*rate[1]*(long?1.5:1))/1e6
}
function aggregate(rows,issues,currentHour){
  const bins=new Map()
  let future=0
  for(const r of rows){
    if(r.totalTokens==null)continue
    const stamp=r.timestamp?Math.floor(Date.parse(r.timestamp)/3600000)+8:null
    // Future records and unallocated prefixes must not distort trend buckets.
    const undated=stamp==null||stamp<0||stamp>currentHour
    if(stamp>currentHour)future++
    const hour=undated?0:stamp
    const model=r.dataSource==='rollout.history_base'?'分页历史':
      /^[a-z0-9][a-z0-9_./:+-]{0,78}$/i.test(r.model??'')&&!/^sk-/i.test(r.model)?r.model:'未知模型'
    const price=r.estimatedCost??(detail?listPrice(r):null)
    const currency=r.currency??(price!=null?'USD':undefined)
    const session=detail&&r.sessionId?r.sessionId.slice(0,24):undefined
    // Never conflate missing components with explicitly reported zeros.
    const coverage=detail?[r.inputTokens,r.outputTokens,r.cacheReadTokens,r.cacheWriteTokens,
      r.reasoningTokens].map(v=>v==null?0:1).join(''):''
    const key=[undated,hour,model,currency,session,coverage,detail&&r.dataSource==='rollout.cumulative_delta'].join('|')
    const b=bins.get(key)??{hour,model,currency,input:null,output:null,total:0,count:0,records:0,cost:0,priced:0}
    if(undated)b.undated=true
    // Recover a missing component only when the measured total and other
    // component establish it. Otherwise mark even a mixed hourly bin partial.
    const input=r.inputTokens??(r.outputTokens!=null?r.totalTokens-r.outputTokens:null)
    const output=r.outputTokens??(r.inputTokens!=null?r.totalTokens-r.inputTokens:null)
    if(input!=null&&input>=0)b.input=(b.input??0)+input
    else b.partialInput=true
    if(output!=null&&output>=0)b.output=(b.output??0)+output
    else b.partialOutput=true
    b.total+=r.totalTokens
    // Explicit counts (including a real zero) take priority over a token heuristic.
    const calls=r.modelCalls??(r.totalTokens>0?1:0)
    b.count+=calls
    if(calls)b.records++
    if(r.dataSource.endsWith('.compaction'))b.compactionTokens=(b.compactionTokens??0)+r.totalTokens
    if(detail){
      b.platform=r.platform
      if(session)b.session=session
      if(!undated){
        const ms=Date.parse(r.timestamp)
        b.firstSeen=Math.min(b.firstSeen??ms,ms)
        b.lastSeen=Math.max(b.lastSeen??ms,ms)
        if(r.contextWindow&&r.inputTokens!=null){
          b.contexts??=[]
          b.contexts.push([ms,r.contextWindow,r.inputTokens,r.cacheReadTokens,r.outputTokens])
        }
      }
      if(r.dataSource==='rollout.cumulative_delta')b.unknownCalls=(b.unknownCalls??0)+calls
    }
    if(detail||r.platform==='Grok'){
      for(const field of ['cacheReadTokens','cacheWriteTokens','reasoningTokens']){
        b[field]=r[field]==null||b[field]===null?null:(b[field]??0)+r[field]
      }
    }
    if(price!=null&&calls){b.cost+=price;b.priced+=calls}
    bins.set(key,b)
  }
  if(future)issues.push(format(future)+' 条时间超前，只计入「全部」')
  const list=[...bins.values()].map(b=>({...b,cost:b.priced?b.cost:null}))
  if(list.some(b=>b.partialInput||b.partialOutput))issues.push('输入或输出缺失，分项只显示已知用量')
  return list
}
const showNames=detail && process.env.READOUT_SESSION_NAMES==='1'
const sources=process.argv.slice(2).filter(name=>Object.hasOwn(roots,name))
const codex=createScanner()
const dshCache=new Map(),miniCache=new Map(),grokCache=new Map()
function report(){
  const today=day(0),week=day(6),currentHour=Math.floor(Date.now()/3600000)+8
  const result={}
  for(const name of sources){
    try{
      const issues=[]
      const root=roots[name]
      let r,quota,bins
      let latest=null,unmatchedSession,waitingTool,reason
      const names=new Map(),parents=new Map(),projects=new Map()
      const sessionKey=id=>hash(name,id).slice(0,24)
      const onName=showNames ? (id,value)=>{
        if(typeof id!=='string'||typeof value!=='string')return
        const title=value.replace(/[\p{Cc}\p{Cf}\s]+/gu,' ').trim()
        if(title)names.set(sessionKey(id),[...title].slice(0,120).join(''))
      } : undefined
      const onProject=showNames ? (id,project)=>{
        if(project)projects.set(sessionKey(id),project)
      } : undefined
      function collect(rows,snapshot){quota=snapshot;bins=aggregate(rows,issues,currentHour)}
      if(name==='DSH')r=scan(root,'prices',collect,{cache:dshCache,onName,onProject})
      if(name==='Codex'){
        const onParent=showNames ? (id,parent)=>parents.set(sessionKey(id),sessionKey(parent)) : undefined
        r=codex([root],collect,{checkState:true,onName,onParent,onProject,onUnmatched:(row,blocker)=>{
          const time=Date.parse(row.timestamp)
          const session=detail?row.sessionId.slice(0,24):undefined
          if(blocker==='tool'){
            if(!waitingTool||time<waitingTool.since)waitingTool={since:time,session}
          }else if(latest===null||time>latest){
            reason=recoveryReasons[blocker]
            latest=Number.isFinite(time)?time:null
            unmatchedSession=session
          }
        }})
        if(onName){
          try{
            const index=read(join(root,'session_index.jsonl'),8<<20)
            for(const line of index.toString().split('\n')){
              if(!line)continue
              try{
                const item=JSON.parse(line)
                onName(item.id,item.thread_name)
              }catch{} // Concurrent append may leave an incomplete last line.
            }
          }catch{} // Older clients may only have the SQLite index.
        }
      }
      if(name==='Grok')r=scanGrok(root,collect,{onName,onProject,cache:grokCache})
      if(name==='MiniMax')r=scanMiniMax(root,collect,{onName,onProject,cache:miniCache})
      if(onName)for(const bin of bins){
        // A review is billed separately, but its generic title does not identify the conversation.
        const parent=bin.model==='codex-auto-review' ? parents.get(bin.session) : undefined
        bin.sessionName=names.get(parent)??names.get(bin.session)
        bin.project=projects.get(parent)??projects.get(bin.session)
      }
      const coverage=[]
      const {message,incompleteRead}=diagnostics(r,issues,coverage)
      const sum=from=>bins.filter(b=>!b.undated&&new Date(b.hour*3600000).toISOString().slice(0,10)>=from)
        .reduce((n,b)=>n+b.total,0)
      const total=r.totals.totalTokens
      if(total!=null&&(!Number.isSafeInteger(total)||bins.reduce((n,b)=>n+b.total,0)!==total))throw Error('mismatch')
      result[name]={quota,bins,values:total==null?[]:[sum(today),sum(week),total],
        ...(incompleteRead?{incompleteRead}:{}),
        ...(message?{unmatched:{message,latest,session:unmatchedSession,reason}}:{}),
        ...(waitingTool?{waitingTool:{...waitingTool,tokens:r.stats.waitingToolTokens}}:{}),
        ...(r.stats.verifiedTailTokens?{verifiedTailTokens:r.stats.verifiedTailTokens}:{}),
        ...(r.stats.awaitingSettlement?{pendingTokens:r.stats.awaitingTokens}:{}),
        compactionTokens:r.stats.compactionTokens??0,historyTokens:r.stats.historyTokens??0,
        issues,coverage,note:issues.length?'部分记录待核对':!r.files?'未找到日志':!r.samples?'暂无用量记录':null}
    }catch{result[name]={bins:[],values:[],note:'读取失败'}}
  }
  return result
}

// The UI owns the clock. While idle this worker blocks on its private pipe.
// A fresh process is used for a manual verification or a source change.
if(process.argv[2]==='--worker'){
  for await(const line of createInterface({input:process.stdin})){
    if(line!=='refresh')break
    console.log(JSON.stringify(report()))
  }
}else console.log(JSON.stringify(report()))
