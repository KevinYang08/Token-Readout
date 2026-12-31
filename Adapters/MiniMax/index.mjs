import {lstatSync} from 'node:fs'
import {join} from 'node:path'
import {bump, fields, hash, num, record, summarize, snapshotStamp, withReadOnlySnapshot,projectHint} from '../../Core/index.mjs'

function readRows(db,stats) {
  const rows = [], occurrences = new Map()
  const hasTurn = db.prepare('PRAGMA table_info(local_runtime_token_usage)').all().some(x=>x.name==='turn_id')
  const query = db.prepare(`
    SELECT id, session_id, ${hasTurn?'turn_id':'NULL AS turn_id'}, ts, model, input_tokens, output_tokens,
           cache_read_tokens, cache_write_tokens, reasoning_tokens, cost_usd,
           CASE WHEN json_valid(raw) THEN json_extract(raw, '$.totalTokens') END AS total
    FROM local_runtime_token_usage ORDER BY id
  `)
  for (const item of query.iterate()) {
    const parts = [item.input_tokens, item.cache_read_tokens, item.cache_write_tokens, item.output_tokens]
    if (parts.some(value => num(value) == null) || !num(item.ts) || item.ts > 8640000000000000 ||
        (item.reasoning_tokens!=null && (num(item.reasoning_tokens)==null || item.reasoning_tokens>item.output_tokens))) {
      bump(stats, 'invalidCounter')
      continue
    }
    if (item.session_id==null || item.session_id==='') { bump(stats,'invalidUsage'); continue }
    // MiniMax Code records cache reads and writes outside input_tokens.
    const inputTokens = item.input_tokens + item.cache_read_tokens + item.cache_write_tokens
    const totalTokens = inputTokens + item.output_tokens
    if (num(totalTokens) == null || (item.total != null && item.total !== totalTokens)) {
      bump(stats, 'inconsistentTotal')
      continue
    }
    const model = typeof item.model==='string' ? item.model.replace(/^minimax\//i, '') : null
    // SQLite row IDs are local. Preserve repeated calls within one millisecond
    // while collapsing the same events re-indexed on another machine.
    const key = hash(item.session_id,item.turn_id,item.ts,model)
    const index = occurrences.get(key)??0
    occurrences.set(key,index+1)
    const row = record('MiniMax', item.session_id, [key,index], item.ts, {
      inputTokens, outputTokens: item.output_tokens, totalTokens,
      cacheReadTokens: item.cache_read_tokens, cacheWriteTokens: item.cache_write_tokens,
      reasoningTokens: item.reasoning_tokens
    }, {model, provider:'minimax'})
    if (Number.isFinite(item.cost_usd) && item.cost_usd > 0) {
      row.estimatedCost = item.cost_usd
      row.currency = 'USD'
    }
    rows.push(row)
  }
  return rows
}

export function scan(root, collect, {onName,onProject,cache}={}) {
  const next = cache ? new Map() : null
  const unique = new Map(), stats = {}
  let files = 0
  for (const dir of new Set(Array.isArray(root)?root:[root])) {
    try {
      const folders = [dir,join(dir,'v2'),join(dir,'v2','sqlite')]
      if (folders.some(folder=>lstatSync(folder,{throwIfNoEntry:false})?.isSymbolicLink())) {
        bump(stats,'inaccessible')
        continue
      }
      const path = join(dir, 'v2', 'sqlite', 'runtime-state.sqlite')
      const file = lstatSync(path, {throwIfNoEntry: false})
      if (!file?.isFile()) { bump(stats,file ? 'inaccessible':'absent'); continue }
      // WAL commits can change the counters without modifying the main DB.
      const version = cache && snapshotStamp(path)
      let entry = cache?.get(path)
      if (!version || !entry || entry.version.main!==version.main || entry.version.wal!==version.wal ||
          entry.version.journal!==version.journal || entry.named!==!!onName || entry.projected!==!!onProject) {
        entry = withReadOnlySnapshot(path, db=>{
          const local = {}, names = []
          const rows = readRows(db,local)
          if(onName||onProject){
            try{
              const columns=new Set(db.prepare('PRAGMA table_info(local_runtime_sessions)').all().map(c=>c.name))
              const select=['session_id']
              if(onName&&columns.has('title'))select.push('title')
              if(onProject)for(const key of ['project_workspace_dir','workspace_dir'])if(columns.has(key))select.push(key)
              for(const item of db.prepare("SELECT "+select.join(',')+" FROM local_runtime_sessions WHERE session_id IN (SELECT session_id FROM local_runtime_token_usage)").iterate()){
                names.push({session_id:item.session_id,title:item.title,
                  project:projectHint(item.project_workspace_dir)??projectHint(item.workspace_dir)})
              }
            }catch{} // Optional metadata is unavailable on older clients.
          }
          return {rows,local,names,version,named:!!onName,projected:!!onProject}
        })
      }
      if(version)next.set(path,entry)
      for(const [key,n] of Object.entries(entry.local))bump(stats,key,n)
      for(const item of entry.names){
        if(item.title!=null)onName?.(item.session_id,item.title)
        onProject?.(item.session_id,item.project)
      }
      files++
      for (const row of entry.rows) {
        const old = unique.get(row.recordId)
        if (old) {
          bump(stats,'duplicateRecord')
          if (fields.some(k=>row[k]!==old[k])) {
            // Keep the first (normally local) ledger on contradictory counters.
            bump(stats,'conflictingRecord')
            continue
          }
          if (old.estimatedCost!=null || row.estimatedCost==null) continue
        }
        unique.set(row.recordId,row)
      }
    } catch (e) {
      bump(stats,e.code==='UNSTABLE_SNAPSHOT'?'unstableSnapshot':'readFailed')
    }
  }
  if(cache){
    cache.clear()
    for(const [path,entry] of next)cache.set(path,entry)
  }
  const rows = [...unique.values()]
  collect?.(rows)
  return {format:'MiniMax Code v2 SQLite',files,stats,
    accuracy:rows.length?'measured':'unknown', ...summarize(rows)}
}
