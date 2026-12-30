// The Mac app supplies one request on stdin. Do not put paths or tickets in argv.
import {homedir} from 'node:os'
import {isAbsolute} from 'node:path'
import {modelDefaults} from './index.mjs'
import {validModel} from './settings.mjs'

const invalid = {state:'invalid'}
const ticket = /^[a-f0-9]{64}$/
const failures = new Set(['invalid','invalidSettings','unsafe','busy','changed','damaged','conflict','runtime'])
const actions = new Set(['status','preview','apply','preview-undo','undo'])

export async function requestModelDefault(input) {
  if (!input || typeof input!=='object' || Array.isArray(input)) return invalid
  const {action,directory,scope,model,confirm}=input
  const keys=['action','directory','scope']
  if (action==='preview'||action==='apply') keys.push('model')
  if (action==='apply'||action==='undo') keys.push('confirm')
  if (!actions.has(action) || !['local','project'].includes(scope) ||
      Object.keys(input).length!==keys.length ||
      keys.some(k=>!Object.hasOwn(input,k)||typeof input[k]!=='string') ||
      !directory.isWellFormed() || !isAbsolute(directory) || /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(directory) ||
      (keys.includes('model')&&!validModel(model)) || (keys.includes('confirm')&&!ticket.test(confirm))) return invalid
  try {
    const result=await modelDefaults({...input,home:homedir()})
    if (action==='status' && result.state==='conflict' && validModel(result.installedModel))
      return {state:'conflict',installedModel:result.installedModel,before:result.before,after:result.after}
    if (failures.has(result.state)) return {state:result.state}
    return result
  } catch (error) {
    // Settings parse errors and filesystem exceptions can contain private data.
    return {state:failures.has(error?.state)?error.state:'runtime'}
  }
}

async function readRequest() {
  if (process.argv.length!==2) return invalid
  const chunks=[]
  let bytes=0
  for await (const chunk of process.stdin) {
    bytes+=chunk.length
    if (bytes>16384) return invalid
    chunks.push(chunk)
  }
  const raw=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(Buffer.concat(chunks))
  const input=JSON.parse(raw)
  // The protocol is a flat string map. Reject duplicate keys, including escaped aliases,
  // before JSON.parse's last value can change the target or turn a preview into a write.
  const strings=raw.match(/"(?:[^"\\]|\\.)*"/g)
  if (!strings || !input || strings.length!==Object.keys(input).length*2) return invalid
  return requestModelDefault(input)
}

if (import.meta.main) {
  const result=await readRequest().catch(()=>invalid)
  console.log(JSON.stringify(result))
}
