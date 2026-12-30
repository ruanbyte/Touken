// One local, read-only inspection per invocation. No snapshots, paths,
// prompts, error details or session identifiers leave the helper.
import {Source} from '../readers/core.mjs'
import {claude,codex} from '../readers/logs.mjs'
import {gitReport} from './index.mjs'
import {branchName,gitLocation,localDirectory} from './evidence.mjs'
import {repository} from './repository.mjs'

const limit=2*1024*1024
const readers=new Map([['codex',codex],['claude',claude]])
const invalid={state:'invalid'}
const path=value=>localDirectory(value) && value.isWellFormed() && !/[\p{Zl}\p{Zp}]/u.test(value)
const shape=(value,keys)=>value!==null && typeof value==='object' && !Array.isArray(value) &&
  Object.keys(value).length===keys.length && keys.every(k=>Object.hasOwn(value,k))
const interval=({from,until})=>Number.isSafeInteger(from) && Number.isSafeInteger(until) &&
  from>=0 && from<until && until<=8640000000000000

function valid(input) {
  const keys=['repo','worktrees','pullRefs','tools','from','until','exclusions','net']
  if (input?.base!==undefined) keys.push('base')
  return shape(input,keys) && interval(input) && path(input.repo) &&
    Array.isArray(input.worktrees) && input.worktrees.length<=32 && input.worktrees.every(path) &&
    typeof input.pullRefs==='boolean' && typeof input.net==='boolean' &&
    Array.isArray(input.tools) && input.tools.length>0 && input.tools.length<=readers.size &&
    new Set(input.tools).size===input.tools.length && input.tools.every(tool=>readers.has(tool)) &&
    Array.isArray(input.exclusions) && input.exclusions.every(x=>
      shape(x,['tool','from','until']) && input.tools.includes(x.tool) && interval(x))
}

// Commands and results appear in file order, which need not be chronological.
// Merge overlapping exclusions once and share one predicate with the final
// usage filter. No timestamp or location can imply permission by itself.
function visibility({from,until,exclusions},tool,locations) {
  const gaps=[]
  for (const g of exclusions.filter(x=>x.tool===tool).sort((a,b)=>a.from-b.from)) {
    const prior=gaps.at(-1)
    if (prior && prior.until>=g.from) prior.until=Math.max(prior.until,g.until)
    else gaps.push({from:g.from,until:g.until})
  }
  return (time,location)=>{
    if (!locations.has(location) || !Number.isSafeInteger(time) || time<from || time>=until) return false
    let low=0,high=gaps.length
    while (low<high) {
      const mid=(low+high)>>>1
      if (gaps[mid].until<=time) low=mid+1
      else high=mid
    }
    return low===gaps.length || gaps[low].from>time
  }
}

async function inspect(input) {
  const home=process.env.HOME
  if (!path(home) || !valid(input)) return invalid
  const {repo,worktrees,base,pullRefs,tools,net}=input
  if (base!==undefined && !branchName(base)) return {state:'base'}
  const locations=new Set([repo,...worktrees].map(gitLocation))
  const events=[],sources=[]
  for (const tool of tools) {
    const reader=new Source(tool,home)
    reader.git=true
    reader.gitVisible=visibility(input,tool,locations)
    await readers.get(tool)(reader)
    const result=reader.result()
    let count=0
    for (const event of result.events) {
      if (!reader.gitVisible(Date.parse(event.at),event.gitLocation)) continue
      events.push(event)
      count++
    }
    sources.push({...result.source,count})
  }

  try {
    const {summary,incomplete,partialHistory,sessionOnly,branches,commits,outputs,worktrees:trees}=
      gitReport({events,sources},{repo,worktrees,base,pullRefs,net,details:true})
    return {state:'ok',report:{total:summary.total,count:summary.count,incomplete,partialHistory,
      sessionOnly,branches,commits,outputs,worktrees:trees}}
  } catch {
    // Git uses the same generic failure for a missing branch and a bad repo.
    // Recheck the root independently only on failure, never exposing stderr.
    if (base!==undefined) {
      try {
        repository(repo,undefined,{worktrees,pullRefs})
        return {state:'base'}
      } catch { /* repository unavailable */ }
    }
    return {state:'repository'}
  }
}

async function readRequest() {
  if (process.argv.length!==2) return invalid
  let size=0
  const chunks=[]
  for await (const chunk of process.stdin) {
    if ((size+=chunk.length)>limit) return {state:'oversize'}
    chunks.push(chunk)
  }
  const raw=new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks))
  let keys=0
  const input=JSON.parse(raw,(key,value)=>{
    if (value!==null && typeof value==='object' && !Array.isArray(value)) keys+=Object.keys(value).length
    return value
  })
  // Detect duplicate keys, including escaped aliases, before selecting any
  // directories or tools. Count only colons outside JSON string literals.
  if ((raw.replace(/"(?:[^"\\]|\\.)*"/g,'').match(/:/g)??[]).length!==keys) return invalid
  return inspect(input).catch(()=>({state:'unavailable'}))
}

if (import.meta.main) {
  const result=await readRequest().catch(()=>invalid)
  const output=JSON.stringify(result)
  console.log(Buffer.byteLength(output)+1>limit ? '{"state":"oversize"}' : output)
}
