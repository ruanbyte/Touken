// One JSON request on stdin per native operation. No directory discovery,
// network listener or transfer. An explicit confirmation pins the old view.
import {isAbsolute} from 'node:path'
import {pairDetails} from './presentation.mjs'

async function input() {
  const chunks=[]
  let n=0
  for await (const chunk of process.stdin) {
    n+=chunk.length
    if(n>4096) throw Error()
    chunks.push(chunk)
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8'))
}
async function request() {
  const [major,minor]=process.versions.node.split('.').map(Number)
  if(major<24 || major===24 && minor<2) return {state:'runtime'}
  const args=await input()
  const {action,folder,confirm}=args
  if (action==='inspect') {
    const {file}=args
    if(process.argv.length!==2 || Object.keys(args).sort().join()!=='action,file' ||
       typeof file!=='string' || !isAbsolute(file) || /[\p{Cc}\p{Cf}]/u.test(file)) throw Error()
    const {loadSnapshot}=await import('../report.mjs')
    const {snapshotDetails}=await import('./summary.mjs')
    return snapshotDetails(await loadSnapshot(file))
  }
  const {openPairView}=await import('./ledger.mjs')
  const write=action==='revoke'
  if(process.argv.length!==2 || !['revoke','status'].includes(action) ||
     Object.keys(args).sort().join()!==(write?'action,confirm,folder':'action,folder') ||
     typeof folder!=='string' || !isAbsolute(folder) || /[\p{Cc}\p{Cf}]/u.test(folder) ||
     write && (typeof confirm!=='string' || !/^[a-f0-9]{64}$/.test(confirm))) throw Error()
  const view=openPairView(folder,write)
  if(write) {
    if(confirm!==view.identity) return {state:'changed'}
    const revoked=view.revoke()
    if(revoked.paired!==false) throw Error()
    return {state:'revoked'}
  }
  const p=pairDetails(view.status())
  if(p.unavailable) throw Error()
  if(!p.paired) return {state:'revoked'}
  if(!p.role || !view.identity) throw Error()
  return {state:'paired',identity:view.identity,role:p.role,lastSync:p.lastSync,failed:p.failed,summary:p.summary}
}
process.stdout.write(JSON.stringify(await request().catch(()=>({state:'unavailable'}))))
