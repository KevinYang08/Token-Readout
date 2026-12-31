import {lstatSync, readdirSync} from 'node:fs'
import {join} from 'node:path'
import {bump, fileStamp, num, read, record, summarize, projectHint} from '../../Core/index.mjs'

// Only the top-level session ledger. Nested agents may already be in modelUsage.
function directories(path, stats) {
  try {
    return readdirSync(path, {withFileTypes:true}).filter(e => e.isDirectory()).map(e => join(path,e.name))
  } catch (error) {
    bump(stats, error.code === 'ENOENT' ? 'absent' : 'inaccessible')
    return []
  }
}
const fields = ['inputTokens','outputTokens','totalTokens','modelCalls']
const valid = u => fields.every(k => num(u?.[k]) != null) &&
  u.inputTokens + u.outputTokens === u.totalTokens && (u.modelCalls > 0 || u.totalTokens === 0)
const matches = (total, parts) => fields.every(k => total[k] === parts.reduce((n,p) => n+p[k],0))
const partialUsage = u => u.usageIsIncomplete || u.usage_is_incomplete
const partial = u => partialUsage(u) || u.costIsPartial || u.cost_is_partial
const date = t => typeof t === 'string' && /^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/.test(t) ? Date.parse(t) : NaN

function turnsOf(doc, stats) {
  const rows = [], seen = new Set()
  const session = doc.session
  let complete = !partialUsage(doc) && !partialUsage(session)
  if (!complete) bump(stats,'incompleteUsage')
  for (const turn of doc.turns) {
    if (!valid(turn) || num(turn.turnNumber) == null || !Number.isFinite(date(turn.endedAt))) {
      bump(stats,'invalidUsage')
      complete = false
      continue
    }
    if (seen.has(turn.turnNumber)) {
      bump(stats,'duplicateTurn')
      continue
    }
    seen.add(turn.turnNumber)
    if (partialUsage(turn)) bump(stats,'incompleteUsage')
    const models = Object.entries(turn.modelUsage ?? {})
    const parts = models.map(([,u]) => u)
    if (!models.length || !parts.every(valid) || !matches(turn,parts)) {
      bump(stats,'inconsistentTotal')
      complete = false
      continue
    }
    if (partialUsage(turn) || parts.some(partialUsage)) complete = false
    for (const [name,u] of models) {
      if (!u.modelCalls) continue
      if (partialUsage(u)) bump(stats,'incompleteUsage')
      // usage.json includes cache reads in input and reasoning in output.
      const optional = [u.cachedReadTokens,u.cacheCreationTokens,u.reasoningTokens]
      const invalid = optional.some(value=>value!=null&&num(value)==null) ||
        (u.cachedReadTokens??0)+(u.cacheCreationTokens??0)>u.inputTokens || u.reasoningTokens>u.outputTokens
      if (invalid) { bump(stats,'invalidCounter'); complete=false }
      const model = /^(?:xai\/)?grok[a-z0-9._:+-]{0,70}$/i.test(name) ? name : null
      const row = record('Grok',doc.sessionId,[turn.turnNumber,name],turn.endedAt,{
        inputTokens:u.inputTokens, outputTokens:u.outputTokens, totalTokens:u.totalTokens,
        cacheReadTokens:invalid ? null : u.cachedReadTokens,
        cacheWriteTokens:invalid ? null : u.cacheCreationTokens,
        reasoningTokens:invalid ? null : u.reasoningTokens
      },{provider:'xAI',model})
      row.modelCalls = u.modelCalls
      if (num(u.costUsdTicks) > 0 && ![doc,session,turn,u].some(partial)) {
        row.estimatedCost = u.costUsdTicks / 1e10
        row.currency = 'USD'
      }
      rows.push(row)
    }
  }
  if (!matches(session,rows)) {
    bump(stats,'incompleteUsage')
    complete = false
  }
  return {rows,complete}
}

function readRoot(root,stats,sessions,withMetadata,cache,next) {
  let files = 0
  try {
    if (lstatSync(root,{throwIfNoEntry:false})?.isSymbolicLink() ||
        lstatSync(join(root,'sessions'),{throwIfNoEntry:false})?.isSymbolicLink()) {
      bump(stats,'inaccessible')
    } else for (const workspace of directories(join(root,'sessions'),stats)) {
      for (const folder of directories(workspace,stats)) {
        try {
          const file = join(folder,'usage.json')
          const info = lstatSync(file,{throwIfNoEntry:false})
          if (!info) continue
          if (!info.isFile()) { bump(stats,'unsupportedFile'); continue }
          files++
          const stamp = cache && fileStamp(file)
          let entry = cache?.get(file)
          if (!entry || !stamp || entry.stamp !== stamp) {
            const doc = JSON.parse(read(file))
            if (!doc?.sessionId || typeof doc.sessionId !== 'string' || !valid(doc.session) || !Array.isArray(doc.turns)) {
              bump(stats,'unsupportedFormat')
              continue
            }
            const local = {}
            const {rows,complete} = turnsOf(doc,local)
            const time = date(doc.updatedAt) || date(rows.at(-1)?.timestamp) || 0
            entry = {id:doc.sessionId,rows,complete,time,local,stamp}
          }
          next?.set(file,entry)
          for (const [k,v] of Object.entries(entry.local)) bump(stats,k,v)
          const {id,rows,complete,time} = entry
          const old = sessions.get(id)
          if (old) {
            bump(stats,'duplicateSession')
            // Never let a newer, partially synced file replace a complete ledger.
            // Price availability does not determine whether the tokens are complete.
            if (old.complete!==complete ? old.complete :
                time < old.time || (time===old.time && rows.length<=old.rows.length)) continue
          }
          let title,project
          if(withMetadata){
            try{
              const summary=JSON.parse(read(join(folder,'summary.json'),1024*1024))
              if(summary.info?.id===id){
                title=summary.generated_title
                project=projectHint(summary.info.cwd)
              }
            }catch{} // Missing metadata must not affect usage.
          }
          sessions.set(id,{time,rows,complete,title,project})
        } catch (e) { bump(stats, e instanceof SyntaxError ? 'malformed' : 'readFailed') }
      }
    }
  } catch { bump(stats,'inaccessible') }
  return files
}

export function scan(root, collect, {onName,onProject,cache}={}) {
  const next = cache ? new Map() : null
  const stats = {}, sessions = new Map()
  let files = 0
  for (const dir of new Set(Array.isArray(root)?root:[root])) files+=readRoot(dir,stats,sessions,onName||onProject,cache,next)
  if(cache){
    cache.clear()
    for(const [file,entry] of next)cache.set(file,entry)
  }
  for(const [id,entry] of sessions){
    onName?.(id,entry.title)
    onProject?.(id,entry.project)
  }
  const rows = [...sessions.values()].flatMap(entry => entry.rows)
  collect?.(rows)
  return {format:'Grok sessions/usage.json', files, stats, accuracy:rows.length?'measured':'unknown',
    modelCalls:rows.reduce((n,r) => n+r.modelCalls,0), ...summarize(rows)}
}
