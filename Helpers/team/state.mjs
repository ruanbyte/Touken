import { t as tr } from '../language.mjs'
import {randomBytes} from 'node:crypto'
import {existsSync,lstatSync,mkdirSync,writeFileSync} from 'node:fs'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {check} from './oidc.mjs'
import {hash} from './wire.mjs'

function privateItem(path,directory=false) {
  const st=lstatSync(path)
  check(directory?st.isDirectory():st.isFile() && st.nlink===1,tr('团队目录和记录不能使用链接', 'Team folders and records can’t be links.'))
  check(st.uid===process.getuid() && !(st.mode & 0o077),tr('请仅允许本人访问团队目录和记录', 'Restrict access to the team folder and records to your account.'))
}

export function openState(dir,create=false) {
  const file=join(dir,'team.sqlite')
  const fresh=create && !existsSync(dir)
  if (fresh) {
    mkdirSync(dir,{mode:0o700})
    writeFileSync(file,'',{flag:'wx',mode:0o600})
  }
  privateItem(dir,true)
  privateItem(file)
  const db=new DatabaseSync(file,{allowExtension:false,timeout:2000})
  db.exec('PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON')
  if (fresh) db.exec(`
    CREATE TABLE team(singleton INTEGER PRIMARY KEY CHECK(singleton=1), service TEXT, key BLOB,
      enabled INTEGER, plan TEXT, session TEXT, mode TEXT, retryAt INTEGER, lastSync INTEGER, result TEXT, revocation TEXT);
    CREATE TABLE days(date TEXT PRIMARY KEY, sent TEXT, pending TEXT);
    INSERT INTO team(singleton,key,enabled) VALUES(1,randomblob(32),0);`)
  return db
}

export function read(db) {
  const row=db.prepare('SELECT * FROM team').get()
  return {...row,service:JSON.parse(row.service),plan:JSON.parse(row.plan)}
}

// Never hold a write transaction across a network call or the browser login.
function edit(db,fn) {
  db.exec('BEGIN IMMEDIATE')
  try {
    const result=fn(read(db))
    db.exec('COMMIT')
    return result
  } catch (e) {
    db.exec('ROLLBACK')
    throw e
  }
}

export function setup(db,service) {
  edit(db,row=>{
    check(!row.enabled,tr('该目录已启用，请先退出', 'This folder is already active. Sign out first.'),'active')
    check(!row.service || row.service.traces===service.traces,tr('该目录已绑定其他接收地址，请核对服务地址', 'The folder is linked to another destination. Check the service address.'),'binding')
    db.prepare('UPDATE team SET service=?,enabled=1,session=NULL,mode=NULL,plan=NULL').run(JSON.stringify(service))
  })
}

export function status(db) {
  const row=read(db)
  const iso=t=>t?new Date(t).toISOString():null
  return {enabled:!!row.enabled,destination:row.service?.traces,issuer:row.service?.issuer,mode:row.enabled?row.mode:null,
    lastSync:iso(row.lastSync),result:row.result,revocation:row.revocation,retryAfter:row.retryAt>Date.now()?iso(row.retryAt):null,
    sent:db.prepare('SELECT COUNT(*) AS count FROM days WHERE sent IS NOT NULL').get().count,
    uncertain:db.prepare('SELECT date FROM days WHERE pending IS NOT NULL ORDER BY date').all().map(r=>r.date)}
}

export function logout(db) {
  db.exec('UPDATE team SET enabled=0,plan=NULL')
}

export function resolveDay(db,date,received) {
  edit(db,({enabled,session})=>{
    check(!enabled || !session,tr('请先停止当前同步', 'Stop the current sync first.'),'active')
    const result=db.prepare(`UPDATE days SET sent=CASE WHEN ? THEN pending ELSE sent END,pending=NULL
      WHERE date=? AND pending IS NOT NULL`).run(Number(received),date)
    check(result.changes===1,tr('该日期没有需要核对的记录', 'There’s nothing to reconcile for this date.'))
    db.exec("UPDATE team SET plan=NULL,result=CASE WHEN EXISTS(SELECT 1 FROM days WHERE pending IS NOT NULL) THEN 'uncertain' ELSE 'resolved' END")
  })
}

function available(db,row) {
  check(row.enabled && !row.session,tr('请先启用团队服务或退出当前同步。异常中断后先 logout 再 setup。', 'Set up the team service or stop the current sync. After an interruption, run logout and then setup.'),'active')
  check(!db.prepare('SELECT 1 FROM days WHERE pending IS NOT NULL').get(),tr('请先运行 status，核对接收结果后用 resolve 逐日确认', 'Run status to check delivery, then use resolve for each day.'),'receipt')
}

export function outgoing(db,days,resend) {
  const find=db.prepare('SELECT sent,pending FROM days WHERE date=?')
  return days.filter(day=>{
    const prior=find.get(day.date)
    check(!prior?.pending,tr('请先核对接收结果', 'Check whether the upload arrived first.'),'receipt')
    if (!prior?.sent) return !resend
    check(prior.sent===hash(day),tr('已发送日期的用量发生变化，已停止。请先与团队管理员核对历史。', 'Usage changed for dates already sent. Sync stopped. Check the history with your administrator.'),'changed')
    return resend
  })
}

export function preview(db,file,range,summary,native=false) {
  return edit(db,row=>{
    available(db,row)
    const days=outgoing(db,summary.days,range.resend)
    const plan={file,range,tools:summary.tools,incomplete:summary.incomplete,
      digest:hash([row.service,summary]),expires:Date.now()+600000,confirm:randomBytes(8).toString('hex')}
    // A device preview cannot authorize a CLI schedule or a different
    // subset if the sent ledger changes between the two processes.
    if (native) plan.native=hash([file,range,days])
    const ready=(!native || !summary.incomplete) && (!!range.every || days.length>0)
    db.prepare('UPDATE team SET plan=?').run(ready?JSON.stringify(plan):null)
    return {service:row.service,range,localSources:summary.tools,incomplete:summary.incomplete,
      fields:tr('UTC 已结束日期的数字汇总，包含缓存读取。缺少的明细字段会省略。附本目录专用的设备、追踪和每日编号。接收方可识别登录身份。', 'Totals for full UTC days include cache reads. Missing details are omitted. Device, tracking and daily IDs are unique to this folder. The recipient can identify your account.'),
      mode:range.every?tr('前台定时，同一文件中今后结束的 UTC 日也会发送，按 Ctrl+C 停止。', 'Keep this process open to send future full UTC days from the same file. Press Ctrl+C to stop.'):
        range.resend?tr('仅重发曾送达且未改变的日期。请先确认接收方已清空对应数据或支持去重。', 'Only previously delivered days with unchanged data will be resent. Confirm that the recipient has cleared those dates or can remove duplicates.'):tr('单次，仅未发送日期。', 'Send once, for days that haven’t been sent yet.'),
      days,confirm:ready?plan.confirm:null,expires:ready?new Date(plan.expires).toISOString():null}
  })
}

export function begin(db,mode,confirm,native=false) {
  return edit(db,row=>{
    available(db,row)
    check(row.plan && row.plan.confirm===confirm && row.plan.expires>Date.now() && !!row.plan.native===native &&
      (row.plan.range.every?'schedule':'push')===mode,tr('确认码或操作不符、已使用或已过期，请重新预览', 'The preview code expired, was used or doesn’t match the action. Preview again.'),'preview')
    check(!row.retryAt || row.retryAt<=Date.now(),tr('服务限流，请用 status 查看可重试时间', 'Rate limited. Run status to see when you can try again.'),'rate')
    const session=randomBytes(16).toString('hex')
    db.prepare("UPDATE team SET session=?,mode=?,plan=NULL,result='starting',revocation=NULL").run(session,mode)
    return {...row,session}
  })
}

export function active(row,id) {
  return !!row.enabled && row.session===id
}

export function checkedEmpty(db,id) {
  db.prepare("UPDATE team SET result='no-changes' WHERE session=? AND enabled=1 AND result='starting'").run(id)
}

// Persist the attempted days BEFORE POST. Even process death between acceptance
// and commit leaves them blocked. Only an explicit refusal clears a reservation.
export function reserve(db,id,batch,service) {
  edit(db,row=>{
    check(active(row,id),tr('本次同步已停止', 'Sync stopped.'))
    if (service) check(hash(row.service)===hash(service),tr('服务配置已改变，请重新预览', 'The service settings changed. Preview again.'),'preview')
    const mark=db.prepare(`INSERT INTO days(date,pending) VALUES(?,?) ON CONFLICT(date)
      DO UPDATE SET pending=excluded.pending WHERE pending IS NULL`)
    for (const day of batch) check(mark.run(day.date,hash(day)).changes===1)
    db.exec("UPDATE team SET result='pending'")
  })
}

export function settle(db,id,batch,{rejected,retryAt}) {
  edit(db,row=>{
    check(row.session===id,tr('会话已结束，请核对接收结果', 'The session ended. Check which records arrived.'),'receipt')
    const settleDay=db.prepare('UPDATE days SET sent=CASE WHEN ? THEN sent ELSE pending END,pending=NULL WHERE date=? AND pending=?')
    for (const day of batch) check(settleDay.run(Number(!!rejected),day.date,hash(day)).changes===1)
    db.prepare(`UPDATE team SET retryAt=?,lastSync=coalesce(?,lastSync),result=?`)
      .run(retryAt,rejected?null:Date.now(),rejected?'HTTP '+rejected:'delivered')
  })
}

export function finish(db,id,result,revocation) {
  db.prepare('UPDATE team SET session=NULL,mode=NULL,result=coalesce(?,result),revocation=? WHERE session=?')
    .run(result,revocation,id)
}
