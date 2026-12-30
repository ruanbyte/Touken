// Private macOS entry point. No shell, no user-supplied paths or project scope.
import { protectionConfiguration } from './index.mjs'

const known = new Set(['invalidSettings','busy','conflict','changed','barrier','custom',
  'restricted','damaged','invalidCode','invalid'])
const ticket = /^[a-f0-9]{64}$/
const invalid = {state:'invalid'}

async function request([action,...args]) {
  if (!import.meta.main || Number(process.versions.node.split('.')[0])<24) return {state:'runtime'}
  if (action==='status' || action==='preview-undo')
    return args.length ? invalid : protectionConfiguration(action)
  if (action==='allow-once') {
    // This short-lived capability must never appear in the process list.
    if (args.length) return invalid
    let code=''
    for await (const chunk of process.stdin) {
      if (chunk.length+code.length>24) return invalid
      code+=chunk.toString('latin1')
    }
    return /^[a-f0-9]{24}$/.test(code) ? protectionConfiguration(action,null,code) : invalid
  }
  if (action==='undo')
    return args.length===1 && ticket.test(args[0]) ? protectionConfiguration(action,null,args[0]) : invalid
  if (action!=='preview' && action!=='apply') return invalid
  const [mode,cap,confirm,authorization]=args
  if (!['warn','block'].includes(mode) || !/^(0|[1-9]\d{0,8})$/.test(cap)) return invalid
  const options={cap:Number(cap),block:mode==='block'}
  if (action==='preview') return args.length===2 ? protectionConfiguration(action,options) : invalid
  const authorized=authorization==='--authorize-block'
  if (args.length!==(authorized?4:3) || authorized!==options.block || !ticket.test(confirm)) return invalid
  return protectionConfiguration(action,options,confirm,authorized)
}

try { console.log(JSON.stringify(await request(process.argv.slice(2)))) }
catch (error) { console.log(JSON.stringify({state:known.has(error?.state)?error.state:'unsafe'})) }
