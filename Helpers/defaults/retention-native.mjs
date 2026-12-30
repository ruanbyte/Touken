// Mac sends a single flat JSON request. Paths come only from the process environment.
import {homedir} from 'node:os'
import {retentionSettings} from './index.mjs'
import {validDays} from './settings.mjs'

const invalid={state:'invalid'}
const actions=new Set(['status','preview','apply','preview-undo','undo'])
const errors=new Set(['invalid','invalidSettings','shorter','blocked','unsafe','busy','changed','damaged','conflict','runtime'])
const daysOrDefault=value=>value===null||validDays(value)

export async function requestRetention(input) {
  if (!input||typeof input!=='object'||Array.isArray(input)) return invalid
  const {action,days,confirm,acceptShorter}=input
  const write=action==='apply'||action==='undo'
  const change=action==='preview'||action==='apply'
  const hasAcceptance=Object.hasOwn(input,'acceptShorter')
  if (!actions.has(action) || !Object.hasOwn(input,'action') ||
      change!==Object.hasOwn(input,'days') || change&&!daysOrDefault(days) ||
      write!==Object.hasOwn(input,'confirm') || write&&(typeof confirm!=='string'||!/^[a-f0-9]{64}$/.test(confirm)) ||
      hasAcceptance&&(!write||acceptShorter!==true) ||
      Object.keys(input).length!==1+Number(change)+Number(write)+Number(hasAcceptance)) return invalid
  try {
    const home=homedir(), config=process.env.CLAUDE_CONFIG_DIR||undefined
    if ([home,config].some(path=>path&&/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(path))) return {state:'unsafe'}
    const result=await retentionSettings({home,config,action,days,confirm,acceptShorter})
    if (action==='status'&&result.state==='conflict'&&daysOrDefault(result.installedDays))
      return {state:'conflict',installedDays:result.installedDays,before:result.before,after:result.after}
    if (errors.has(result.state)) return {state:result.state}
    return result
  } catch (error) {
    return {state:errors.has(error?.state)?error.state:'runtime'}
  }
}

async function readRequest() {
  if (process.argv.length!==2) return invalid
  const chunks=[]
  let bytes=0
  for await (const chunk of process.stdin) {
    bytes+=chunk.length
    if (bytes>2048) return invalid
    chunks.push(chunk)
  }
  const raw=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(Buffer.concat(chunks))
  // Reject fractional tokens even if JS would round them to integers.
  const data=JSON.parse(raw,(_,value,context)=>{
    if (typeof value==='number'&&!/^[1-9]\d{0,4}$/.test(context.source)) throw Error()
    return value
  })
  // In a flat map each property contributes one colon outside quoted strings.
  const fields=raw.replace(/"(?:[^"\\]|\\.)*"/g,'').split(':').length-1
  if (!data || fields!==Object.keys(data).length) return invalid
  return requestRetention(data)
}

if (import.meta.main) console.log(JSON.stringify(await readRequest().catch(()=>invalid)))
