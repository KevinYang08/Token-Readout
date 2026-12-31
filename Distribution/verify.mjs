// Run using the Node executable inside the tested app. No account or real logs needed.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import {join,dirname} from 'node:path'
import {tmpdir} from 'node:os'
import {spawnSync} from 'node:child_process'
import {zstdCompressSync} from 'node:zlib'
import {DatabaseSync} from 'node:sqlite'

const c=dirname(dirname(process.execPath))
const exe=join(c,'MacOS/TokenReadoutTrial')
assert(fs.existsSync(exe),'请使用受测应用的 Contents/Helpers/node 运行验收')
const root=fs.mkdtempSync(join(tmpdir(),'Readout-QA-'))
const make=d=>(fs.mkdirSync(d,{recursive:true}),d)
const home=name=>make(join(root,name))
const today=new Date().toISOString(), past='2024-02-05T00:00:00Z'
let passed=0
function check(name,dir,expected){
  const p=spawnSync(exe,['--check'],{cwd:dir,env:{HOME:dir,PATH:'/usr/bin:/bin',LANG:'en_US.UTF-8'},encoding:'utf8',timeout:20000})
  assert.equal(p.status,0,p.error?.message||'自检失败')
  const rows=p.stdout.trim().split('\n').map(s=>s.split(' '))
  assert.deepEqual(rows.map(r=>r[0]),['DSH','Codex','MiniMax','Grok'])
  assert.deepEqual(rows.map(r=>+r[1]),expected)
  for (const [key,sum,bins,note] of rows){
    if(+sum===0) assert.equal(+bins,0)
    else {assert(+bins>0);assert.equal(note,'OK')}
  }
  passed++
  console.log('通过',name,expected.join('/'))
}
const line=o=>JSON.stringify(o)+'\n'
function codex(id,timestamp,n){
  const v={input_tokens:n-2,output_tokens:2,total_tokens:n,cached_input_tokens:1,reasoning_output_tokens:1}
  return line({type:'session_meta',timestamp,payload:{id,cli_version:'0.177.3'}})+
    line({type:'event_msg',timestamp,payload:{type:'token_count',info:{total_token_usage:v,last_token_usage:v}}})
}
try{
  check('无日志',home('empty'),[0,0,0,0])
  const a=home('单平台 测试'), logs=make(join(a,'.codex/sessions'))
  const first=join(logs,'one.jsonl')
  fs.writeFileSync(first,codex('a',today,10))
  check('仅 Codex',a,[0,10,0,0])
  // Second event reports cumulative 20 and a 10-token increment.
  const entry=JSON.parse(codex('a',today,20).split('\n')[1])
  entry.payload.info.last_token_usage=JSON.parse(codex('a',today,10).split('\n')[1]).payload.info.last_token_usage
  fs.appendFileSync(first,line(entry))
  check('新写入后刷新',a,[0,20,0,0])
  check('重复刷新去重',a,[0,20,0,0])
  const hist=home('history')
  const archive=make(join(hist,'.codex/archived_sessions'))
  fs.writeFileSync(join(archive,'old.jsonl'),codex('old',past,29))
  check('仅历史归档',hist,[0,29,0,0])
  fs.copyFileSync(join(archive,'old.jsonl'),join(make(join(hist,'.codex/sessions')),'same.jsonl'))
  fs.writeFileSync(join(hist,'.codex/sessions/new.jsonl'),codex('b',today,16))
  check('历史与当前去重',hist,[0,45,0,0])
  const d=home('dsh')
  const folder=make(join(d,'.dsh/sessions/demo'))
  fs.writeFileSync(join(folder,'session.v4.jsonl.zstd'),zstdCompressSync(Buffer.from(
    line({type:'session',version:4,id:'demo',isSeeded:false})+
    line({type:'assistant/message',time:Date.now(),seq:0,data:{usage:{inputTokens:2,outputTokens:3,cacheReadTokens:5,totalTokens:10}}})
  )))
  check('仅 DeepSeek Harness',d,[10,0,0,0])
  const m=home('mini')
  const path=join(make(join(m,'.minimax/v2/sqlite')),'runtime-state.sqlite')
  const db=new DatabaseSync(path)
  db.exec('CREATE TABLE local_runtime_token_usage(id,session_id,ts,model,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,reasoning_tokens,cost_usd,raw)')
  db.prepare("INSERT INTO local_runtime_token_usage VALUES(1,'a',?,'minimax/MiniMax-M4',2,3,5,7,1,0,null)").run(Date.now())
  db.close()
  const before=fs.readFileSync(path)
  check('仅 MiniMax Code',m,[0,0,17,0])
  assert.deepEqual(fs.readFileSync(path),before)
  const g=home('grok')
  const ledger=join(make(join(g,'.grok/sessions/demo/only')),'usage.json')
  const session={inputTokens:13,outputTokens:7,totalTokens:20,modelCalls:3}
  const usage={...session,cachedReadTokens:10,cacheCreationTokens:1,reasoningTokens:4,costUsdTicks:1000000000}
  const data=JSON.stringify({sessionId:'sample',updatedAt:today,session,
    turns:[{turnNumber:1,endedAt:today,...session,modelUsage:{'grok-4.7-build':usage}}]})
  fs.writeFileSync(ledger,data)
  check('仅 Grok',g,[0,0,0,20])
  assert.equal(fs.readFileSync(ledger,'utf8'),data)
  for(const [src,folder] of [[a,'.codex'],[d,'.dsh'],[m,'.minimax']]){
    fs.cpSync(join(src,folder),join(g,folder),{recursive:true})
  }
  check('四平台合并',g,[10,20,17,20])
  console.log('全部通过',passed)
}finally{fs.rmSync(root,{recursive:true,force:true})}
