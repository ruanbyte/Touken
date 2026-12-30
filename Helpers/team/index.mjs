import { t as tr, UserError } from '../language.mjs'
import {parseArgs} from 'node:util'
import {dirname,resolve} from 'node:path'
import {mkdirSync} from 'node:fs'
import {setTimeout as sleep} from 'node:timers/promises'
import {check,credentials,discover} from './oidc.mjs'
import {allowedNumbers,day,hash,payload,post,summary,windowFor} from './wire.mjs'
import {openState,read,setup,status,logout,resolveDay,outgoing,preview,begin,active,checkedEmpty,reserve,settle,finish} from './state.mjs'



const commands={
  setup:['url'],preview:['file','from','until','every','resend'],push:['confirm'],schedule:['confirm'],
  status:[],logout:[],resolve:['day','received','not-received']
}
function parse(action,argv,selection) {
  check(Object.hasOwn(commands,action),tr('请查看 team --help', 'See team --help.'))
  const options=Object.fromEntries(['state',...commands[action]].map(k=>[k,
    {type:['resend','received','not-received'].includes(k)?'boolean':'string'}]))
  const {values,tokens}=parseArgs({args:argv,options,tokens:true})
  check(new Set(tokens.map(t=>t.name)).size===tokens.length && values.state?.trim(),tr('每个选项只填一次，请指定 --state', 'Specify --state and use each option only once.'))
  const required=commands[action][0]
  check(!required || values[required]?.trim() || action==='preview' && selection,tr('缺少必要参数，请查看 team --help', 'Missing required options. See team --help.'))
  if (action==='resolve') check(!!values.received!==!!values['not-received'],tr('请先核对服务端，明确选择已接收或未接收', 'Check with the server, then choose --received or --not-received.'))
  if (values.every!==undefined) values.every=Number(values.every)
  return values
}

async function send(db,run,days,login,signal) {
  const {session,service,key}=run
  for (let i=0;i<days.length;i+=service.max) {
    const batch=days.slice(i,i+service.max)
    const body=payload(batch,key)
    const bearer=await login.bearer()
    signal.throwIfAborted()
    reserve(db,session,batch,service)
    let receipt
    try {
      receipt=await post(service.traces,body,bearer,signal)
    } catch {
      throw new UserError(tr('接收结果不明，未自动重发。请运行 status，并与团队管理员按日期核对。', 'Receipt unknown. Nothing was resent. Run status and check the dates with your team administrator.'),'receipt')
    }
    settle(db,session,batch,receipt)
    if (receipt.rejected) {
      if (receipt.rejected===429 && run.plan.range.every) return
      throw new UserError(tr('服务已拒绝本批用量。请查看 status，排查后重新预览。', 'The service rejected this batch. Run status, resolve the issue and preview again.'),'rejected')
    }
  }
}

// Initial consent binds the displayed dates, source set, exact numbers,
// destination and schedule. Future ticks may add only newly closed UTC days.
async function transmit(db,mode,confirm,{show,wait,notify,native}) {
  const run=begin(db,mode,confirm,!!native)
  const {session,plan,service}=run
  const {range,file}=plan
  const controller=new AbortController()
  const stop=()=>controller.abort()
  native?.signal.addEventListener('abort',stop,{once:true})
  const login=credentials(service,controller.signal,show)
  const timer=setInterval(()=>{
    try { if (!active(read(db),session)) stop() } catch { stop() }
  },1000)
  for (const signal of ['SIGINT','SIGTERM']) process.once(signal,stop)
  let failure,delivered=false
  try {
    const first=await summary(file,range,!!native,plan.tools)
    controller.signal.throwIfAborted()
    check(hash([service,first])===plan.digest,tr('快照与预览内容不符，请重新预览', 'The snapshot no longer matches. Preview again.'),'preview')
    const days=outgoing(db,first.days,range.resend)
    if (native) check(!first.incomplete &&
      (range.every ? file===null && !range.resend && [60,1440].includes(range.every) : days.length>0) &&
      plan.native===hash([file,range,days]),tr('发送范围已变化，请重新预览', 'The upload scope changed. Preview again.'),'preview')
    if (range.every) await login.bearer()
    await send(db,run,days,login,controller.signal)
    if (native && range.every && !days.length) checkedEmpty(db,session)
    // For a one-shot upload the final receipt is authoritative, even if
    // the window closes while the separate token revocation is pending.
    delivered=!range.every && days.length>0
    let through=range.until,digest=plan.digest
    while (range.every && !controller.signal.aborted) {
      const interval=range.every*60000
      const info=status(db)
      notify(native?{...info,url:service.url,every:range.every,nextCheck:new Date(Date.now()+interval).toISOString()}:info)
      await wait(interval,undefined,{signal:controller.signal})
      const row=read(db)
      if (!active(row,session)) break
      check(hash(service)===hash(row.service),tr('服务已变化，定时同步已停止', 'The service changed. Scheduled sync stopped.'),'schedule')
      if (row.retryAt>Date.now()) continue
      const until=day(Date.now())
      const next=await summary(file,{...range,until},!!native,plan.tools)
      controller.signal.throwIfAborted()
      const historical=next.days.filter(d=>d.date<through)
      check(until>=through && (!native || !next.incomplete) &&
        hash([service,{...next,days:historical}])===digest,tr('快照来源或已预览历史发生变化，定时同步已停止。请重新预览。', 'The source or previously reviewed activity changed. Scheduled sync stopped. Preview again.'),'schedule')
      await send(db,run,outgoing(db,next.days,false),login,controller.signal)
      // A later scan cannot quietly remove days already observed this run.
      if (native) { through=until; digest=hash([service,next]) }
    }
  } catch (error) {
    if (error.name!=='AbortError' && !(native && range.every && controller.signal.aborted)) failure=error
  } finally {
    clearInterval(timer)
    // A stalled revocation endpoint must not keep a cancelled worker alive.
    const revocation=await login.revoke(native && range.every ? AbortSignal.timeout(4000) : undefined)
    native?.signal.removeEventListener('abort',stop)
    for (const signal of ['SIGINT','SIGTERM']) process.removeListener(signal,stop)
    const result=read(db).result
    const interrupted=native && !range.every && controller.signal.aborted && !delivered
    finish(db,session,result==='pending'?'uncertain':result.startsWith('HTTP ')?null:
      failure || interrupted?'failed':result==='starting'?'no-changes':null,revocation)
    if (revocation==='unsupported' || revocation==='unconfirmed')
      console.error(tr('未确认远端撤销，已结束本地登录。需要时请在登录服务中撤销授权。', 'Signed out locally. Remote revocation couldn’t be confirmed. Revoke access through your sign-in provider if needed.'))
  }
  if (failure) throw failure
  if (native && !range.every) check(!controller.signal.aborted && read(db).enabled && read(db).result==='delivered',
    tr('本次发送已停止，请核对接收结果', 'Upload stopped. Check what arrived.'),'receipt')
  return status(db)
}

// Tests replace only terminal interaction and the delay. Discovery, callback,
// token exchange, OTLP and revocation still run through real loopback HTTP.
async function execute(argv,{show=url=>console.error(tr('请在浏览器打开以下登录地址，五分钟内完成登录。\n', 'Open this address in your browser and sign in within five minutes.\n')+url),
  wait=sleep,notify=state=>console.log(JSON.stringify(state)),native}={}) {
  const [action,...rest]=argv
  const opts=parse(action,rest,native?.tools)
  native?.signal.throwIfAborted()
  const service=action==='setup'?await discover(opts.url,native?.signal):null
  native?.signal.throwIfAborted()
  if (native && service) mkdirSync(dirname(opts.state),{recursive:true,mode:0o700})
  const db=openState(resolve(opts.state),action==='setup')
  try {
    if (action==='setup') setup(db,service)
    if (action==='logout') logout(db)
    if (action==='resolve') resolveDay(db,opts.day,!!opts.received)
    if (action==='preview') {
      const file=opts.file ? resolve(opts.file) : null,range=windowFor(opts)
      const data=await summary(file,range,!!native,native?.tools)
      native?.signal.throwIfAborted()
      const result=preview(db,file,range,data,!!native)
      if (native) {
        const {days,localSources,incomplete,confirm,expires,service}=result
        return {...range,days,localSources,incomplete,incompleteTools:data.incompleteTools,confirm,expires,destination:service.traces,
          issuer:service.issuer,authorization:service.authorize}
      }
      // Show the actual OTLP envelope too, including the per-state opaque tags.
      const {key}=read(db)
      const {confirm,expires,...display}=result
      return {...display,allowedNumbers,otlp:payload(result.days,key),expires,confirm}
    }
    const result=action==='push' || action==='schedule'
      ? await transmit(db,action,opts.confirm,{show,wait,notify,native}) : status(db)
    return native?{...result,url:read(db).service?.url}:result
  } finally { db.close() }
}

export async function runTeam(argv,hooks) {
  try { return await execute(argv,hooks) }
  catch (error) {
    // No untrusted response body, URL query, file content or local path in errors.
    if (error instanceof UserError) throw error
    throw new UserError(tr('团队操作失败，请检查网络、服务、私有状态目录和本机快照。用 team --help 查看用法。', 'The team command failed. Check the connection, service, private state folder and local snapshot. See team --help.'))
  }
}
