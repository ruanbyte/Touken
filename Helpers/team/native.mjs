import { t as tr } from '../language.mjs'
// One request per Mac worker. Keep the input pipe open for the lifetime of
// the grant, including login and foreground schedule updates.
import {lstatSync} from 'node:fs'
import {homedir} from 'node:os'
import {isAbsolute,join} from 'node:path'

const controller=new AbortController(),{signal}=controller
const line=value=>JSON.stringify(value)+'\n'
const exact=(args,...keys)=>Object.keys(args).length===keys.length+1 && keys.every(k=>Object.hasOwn(args,k))
const validText=value=>typeof value==='string' && value.length>0 && !/[\p{Cc}\p{Cf}]/u.test(value)
const error=message=>({state:'error',message})
const invalid=error(tr('请求无效，请重新选择操作和用量来源。', 'Invalid request. Choose the action and usage source again.'))

function failure(cause) {
  // Never forward a server response, filesystem exception, or command line.
  switch (cause?.reason) {
    case 'dates': return error(tr('请选择最近 180 个已结束的 UTC 日内的有效日期范围。', 'Choose a date range within the last 180 full UTC days.'))
    case 'schedule': return error(tr('来源、服务或已核对的用量有变化。定时同步已停止，请重新预览。', 'The source, service or reviewed usage changed. Scheduled sync stopped. Preview again.'))
    case 'preview': return error(tr('预览已过期、已使用或用量有变化。请重新核对后再发送。', 'The preview expired, was already used or covers different usage. Review it again before sending.'))
    case 'rate': return error(tr('团队服务正在限流，请在可重试时间之后再发送。', 'The team service is rate limiting requests. Wait until the next retry time.'))
    case 'receipt': return error(tr('部分日期的接收结果不明。请先与管理员核对，确认后再发送。', 'Receipt is uncertain for some dates. Check with your administrator before sending again.'))
    case 'changed': return error(tr('已发送日期的用量有变化，请先与管理员核对历史。', 'Usage changed for dates already sent. Check the history with your administrator.'))
    case 'login': return error(tr('登录未完成，请核对登录服务并重新预览。', 'Sign-in didn’t finish. Check the sign-in service and preview again.'))
    case 'url': return error(tr('请使用团队提供的 HTTPS 地址，不要包含账号或查询参数。', 'Use the HTTPS address supplied by your team. Omit credentials and query parameters.'))
    case 'binding': return error(tr('本机已绑定另一接收地址，请核对原团队服务地址。', 'This device is linked to another destination. Check the original team service address.'))
    case 'active': return error(tr('请检查是否已启用团队服务或仍在同步。异常中断后请先退出再重新连接。', 'Check whether the team service is enabled or syncing. If interrupted, sign out and reconnect.'))
    case 'rejected': return error(tr('团队服务拒绝了本批用量，请查看状态并联系管理员。', 'The team service rejected this batch. Check the status and contact your administrator.'))
    case 'source': return error(tr('请检查本机来源是否可读，或重新选择完整的本机用量快照。', 'Check read access to the local source or choose a complete local snapshot.'))
    default: return error(tr('团队操作未完成，请检查服务地址、网络和本机访问权限。', 'Couldn’t complete the team action. Check the server address, network and local permissions.'))
  }
}

async function request(args) {
  const [major,minor]=process.versions.node.split('.').map(Number)
  if (major<24 || major===24 && minor<2) return error(tr('需要 Node.js 24.2 或更高版本。', 'Node.js 24.2 or later required.'))
  if (process.argv.length!==2 || !args || !Object.hasOwn(args,'action')) return invalid
  const {action,url,file,tools,confirm,day,received,from,until,resend,every}=args
  const home=homedir(),library=join(home,'Library'),support=join(library,'Application Support')
  const folder=join(support,'Token Preview Team')
  const command=[action,'--state',folder]
  switch (action) {
    case 'status': case 'logout':
      if (!exact(args)) return invalid
      break
    case 'setup':
      if (!exact(args,'url') || !validText(url)) return invalid
      command.push('--url',url)
      break
    case 'preview': {
      const source=file===undefined?'tools':'file'
      if (source==='file') {
        if (!validText(file) || !isAbsolute(file)) return invalid
        command.push('--file',file)
      } else if (!Array.isArray(tools) || !tools.length) return invalid
      if (exact(args,source,'from','until','resend')) {
        if (![from,until].every(d=>typeof d==='string' && /^\d{4}-\d\d-\d\d$/.test(d)) ||
            typeof resend!=='boolean') return invalid
        command.push('--from',from,'--until',until)
        if (resend) command.push('--resend')
      } else if (exact(args,'tools','every') && [60,1440].includes(every)) command.push('--every',String(every))
      else if (!exact(args,source)) return invalid
      break
    }
    case 'push': case 'schedule':
      if (!exact(args,'confirm') || typeof confirm!=='string' || !/^[a-f0-9]{16}$/.test(confirm)) return invalid
      command.push('--confirm',confirm)
      break
    case 'resolve':
      if (!exact(args,'day','received') || typeof received!=='boolean' || typeof day!=='string' ||
          !/^\d{4}-\d\d-\d\d$/.test(day) || !Number.isFinite(Date.parse(day)) ||
          new Date(day).toISOString().slice(0,10)!==day) return invalid
      command.push('--day',day,received?'--received':'--not-received')
      break
    default: return invalid
  }
  for (const path of [library,support,folder]) {
    const info=lstatSync(path,{throwIfNoEntry:false})
    if (!info && action==='status') return {state:'idle'}
    if (info && !info.isDirectory()) return error(tr('请检查本机团队目录权限，不能使用链接。', 'Check permissions on the local team folder. Links aren’t supported.'))
  }
  const {runTeam}=await import('./index.mjs')
  const show=url=>{
    signal.throwIfAborted()
    process.stdout.write(line({state:'login',url}))
  }
  const notify=update=>{
    signal.throwIfAborted()
    process.stdout.write(line({state:'scheduled',...update}))
  }
  const result=await runTeam(command,{show,notify,native:{tools,signal}})
  return {state:action==='push'?'sent':action==='preview'?'preview':'status',...result}
}

let pending=Buffer.alloc(0),started=false,done=false
function finish(result) {
  if (done) return
  done=true
  if (signal.aborted) process.exit(0)
  process.stdout.write(line(result),()=>process.exit(0))
}
function cancel() {
  controller.abort()
  if (!started || done) process.exit(0)
}
for (const event of ['SIGTERM','SIGINT','SIGHUP']) process.once(event,cancel)
process.stdin.once('end',cancel)
process.stdin.once('error',cancel)
process.stdout.once('error',cancel)
process.stdin.on('data',chunk=>{
  if (started) return cancel()
  if (pending.length+chunk.length>16384) return finish(invalid)
  pending=Buffer.concat([pending,chunk])
  const end=pending.indexOf(10)
  if (end<0) return
  if (end!==pending.length-1) return finish(invalid)
  let args
  try { args=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(pending)) }
  catch { return finish(invalid) }
  pending=Buffer.alloc(0)
  started=true
  setImmediate(()=>{
    if (signal.aborted) process.exit(0)
    request(args).catch(failure).then(finish)
  })
})
