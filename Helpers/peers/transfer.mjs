// Native one-shot child. Its stdin pipe is the lifetime of the grant. No
// snapshot path, invitation, session text, or reusable proof is written out.
import {homedir,networkInterfaces} from 'node:os'
import {isAbsolute} from 'node:path'

const timeout=180_000
const stop=new AbortController()
let server,finished=false
const line=result=>JSON.stringify(result)+'\n'
function finish(state) {
  if (finished) return
  finished=true
  stop.abort()
  server?.close()
  // Exiting this dedicated child also closes unauthenticated connections
  // still in TLS negotiation. Success waits for the final proof to flush.
  if (!state) process.exit(0)
  process.stdout.write(line({state}),()=>process.exit(0))
}
for (const event of ['SIGINT','SIGTERM','SIGHUP']) process.once(event,()=>finish())
process.stdin.once('end',()=>finish())
process.stdin.once('error',()=>finish())
process.stdout.once('error',()=>process.exit(0))

class Problem extends Error {}
const reject=state=>{ throw new Problem(state) }
const path=value=>typeof value==='string' && isAbsolute(value) && !/[\p{Cc}\p{Cf}]/u.test(value)
const exactly=(value,fields)=>value && typeof value==='object' && !Array.isArray(value) &&
  Object.keys(value).length===fields.length && fields.every(k=>Object.hasOwn(value,k))

async function run() {
  const [major,minor]=process.versions.node.split('.').map(Number)
  if (major<24 || major===24 && minor<2) return finish('runtime')
  if (process.argv.length!==2) return finish('invalid')
  const {address,privateIP,servePeer,syncPeer}=await import('./index.mjs')
  const {openPairView,checkSnapshot,secretFor}=await import('./ledger.mjs')
  const {prepare,prepareSnapshot}=await import('./summary.mjs')
  const {names}=await import('../report.mjs')
  let phase='preview',view,state,role,local,hosts
  const deadline=setTimeout(()=>finish('expired'),timeout)
  function check() {
    stop.signal.throwIfAborted()
    try {
      if (view.status().role!==role) reject('changed')
    } catch { reject('changed') }
  }
  function history() {
    check()
    const key=secretFor(state,role)
    try { checkSnapshot(state,role,key,local) }
    catch { check(); reject('older') }
    finally { key.fill(0) }
  }
  async function preview(args) {
    const {action,folder,identity,tools,file}=args??{}
    if (action!=='preview' || !exactly(args,['action','folder','identity',tools===undefined?'file':'tools']) ||
        !path(folder) || typeof identity!=='string' || !/^[0-9a-f]{64}$/.test(identity)) reject('invalid')
    if (tools===undefined ? !path(file) : !Array.isArray(tools) || !tools.length ||
        tools.length!==new Set(tools).size || !tools.every(t=>typeof t==='string' && Object.hasOwn(names,t))) reject('invalid')
    state=folder
    view=openPairView(state)
    if (view.identity!==identity) reject('changed')
    role=view.status().role
    if (!['server','client'].includes(role)) reject('changed')
    const key=secretFor(state,role)
    try {
      if (tools) {
        const {scanSnapshot}=await import('../readers/index.mjs')
        const data=await scanSnapshot({home:homedir(),tools,usageOnly:true})
        local=prepareSnapshot(data,key,Date.parse(data.capturedAt))
      } else local=await prepare(file,key,{complete:true})
    } finally { key.fill(0) }
    check()
    const {total,count,uncertain,incomplete}=local.aggregate
    if (!count) reject(incomplete?'unavailable':'empty')
    history()
    hosts=[...new Set(Object.values(networkInterfaces()).flat().filter(n=>!n.internal && privateIP(n.address))
      .map(n=>n.address))].sort()
    // Recheck even while waiting for the user, and during idle handshakes.
    setInterval(()=>{ try { check() } catch { finish('changed') } },500).unref()
    phase='start'
    deadline.refresh()
    process.stdout.write(line({state:'ready',role,total,count,uncertain,incomplete,hosts,details:local.details}))
  }
  async function start(args) {
    const {action,host,port}=args??{}
    if (action!=='start' || !exactly(args,['action','host','port'])) reject('invalid')
    try { address(host,port,role==='server') } catch { reject('invalid') }
    if (role==='server' && !hosts.includes(host) && !host.startsWith('127.')) reject('invalid')
    history()
    deadline.refresh()
    function done(error) {
      try { check() } catch { return finish('changed') }
      finish(error?'failed':'synced')
    }
    const single={local,check,signal:stop.signal,synced:done,failed:()=>done(true)}
    const options={state,host,port}
    try {
      if (role==='client') {
        await syncPeer(options,single)
        return done()
      }
      server=await servePeer(options,single)
      server.once('error',single.failed)
      check()
      deadline.refresh()
      process.stdout.write(line({state:'listening',port:server.address().port}))
    } catch { done(true) }
  }
  let pending=Buffer.alloc(0)
  process.stdin.on('data',chunk=>{
    if (finished) return
    if (phase==='busy' || pending.length+chunk.length>16384) return finish('invalid')
    pending=Buffer.concat([pending,chunk])
    const end=pending.indexOf(10)
    if (end<0) return
    if (end!==pending.length-1) return finish('invalid')
    let args
    try { args=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(pending)) }
    catch { return finish('invalid') }
    pending=Buffer.alloc(0)
    const request=phase==='preview'?preview:start
    phase='busy'
    request(args).catch(error=>finish(error instanceof Problem?error.message:'unavailable'))
  })
}
run().catch(()=>finish('runtime'))
