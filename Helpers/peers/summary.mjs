import { t as tr, UserError } from '../language.mjs'
// Only the allow-listed aggregate crosses the wire. Amounts for individual events
// stay here: each side can subtract its own copy of a verified overlap.
import {createHmac,timingSafeEqual} from 'node:crypto'
import {lstat,stat} from 'node:fs/promises'
import {dirname} from 'node:path'
import {loadSnapshot,normalize} from '../report.mjs'

export function requirePeer(condition,message) {
  if (!condition) throw new UserError(message ?? tr('配对数据无效', 'Invalid pairing data.'), message ? undefined : 'pairing')
}
function count(value) {
  requirePeer(Number.isSafeInteger(value) && value >= 0)
  return value
}
const day = time => new Date(time).toISOString().slice(0,10)
const midnight = date => Date.parse(date+'T00:00:00Z')
const maxEvents = 240000

// A local view of the verified file only. Keep these labels out of the
// aggregate so they can never enter the peer payload or the receipt.
export function snapshotDetails({events,sources,restricted}) {
  const counts=new Map(sources.map(s=>[s.tool,0]))
  requirePeer(!restricted && counts.size===sources.length,tr('请选择完整的本机累计快照', 'Choose a complete, cumulative local snapshot.'))
  let first,last
  for (const {tool,at} of events) {
    requirePeer(counts.has(tool))
    counts.set(tool,counts.get(tool)+1)
    const date=at.slice(0,10)
    if(!first || date<first) first=date
    if(!last || date>last) last=date
  }
  requirePeer(sources.every(s=>counts.get(s.tool)===s.count &&
    (!s.count || s.status==='ok' || s.status==='partial')),tr('快照中的记录与来源范围不符', 'Some records don’t match the snapshot’s source list.'))
  return {first,last,tools:[...counts.keys()].sort()}
}

// With ongoing sharing the file itself may be atomically replaced. Pin its
// parent and the approved tools instead. Never put this scope into aggregate.
async function directory(file) {
  const parent = await stat(dirname(file),{bigint:true})
  return String(parent.dev)+'/'+String(parent.ino)
}
export async function prepare(file,secret,{follow=false,scope,complete=false}={}) {
  const parent = follow && await directory(file)
  if (scope) requirePeer(parent===scope.parent,tr('快照目录已更换，已暂停本次汇总', 'The snapshot folder changed. Sync paused.'))
  const before = await lstat(file)
  requirePeer(before.isFile(),tr('请选择本机的常规快照文件', 'Choose a regular local snapshot file.'))
  if (follow) requirePeer(before.nlink===1 && (
    before.uid===process.getuid() && !(before.mode & 0o022)),
    tr('自动汇总需要本人拥有的独立文件', 'Automatic sync requires a file you own with no other hard links.'))
  const data = await loadSnapshot(file)
  const {events,sources,restricted} = data
  const after = await lstat(file)
  requirePeer(['dev','ino','size','mtimeMs','ctimeMs'].every(k => before[k] === after[k]),tr('快照正在更新，请重试', 'The snapshot is being updated. Try again.'))
  const details=complete ? snapshotDetails(data) : undefined
  if (follow) {
    const tools = new Set(sources.map(s=>s.tool))
    requirePeer(!restricted && tools.size && events.every(e=>tools.has(e.tool)) && parent===await directory(file),
      tr('自动汇总需要完整的本机快照，请检查来源和目录', 'Automatic sync requires a complete local snapshot. Check the sources and folder.'))
    const selection = [...tools].sort().join(',')
    if (scope) requirePeer(scope.tools===selection,tr('快照中的工具范围改变，已暂停本次汇总', 'The snapshot’s list of tools changed. Sync paused.'))
    scope = {parent,tools:selection}
  }
  const local=prepareSnapshot(data,secret,before.mtimeMs,scope)
  if (details) local.details=details
  return local
}

// Scans never need a temporary file. Retain just the same proof inputs as
// a file-backed exchange, not the source rows, labels, or session content.
export function prepareSnapshot(snapshot,secret,mtime,scope) {
  const {events,sources,restricted}=normalize(snapshot)
  requirePeer(Number.isFinite(mtime),tr('快照时间无效', 'Invalid snapshot time.'))
  requirePeer(events.length <= maxEvents,tr('单次配对汇总最多支持 24 万条记录', 'One sync can include up to 240,000 records.'))
  const tag = parts => createHmac('sha256',secret).update('token-preview/1/overlap/')
    .update(JSON.stringify(parts)).digest().subarray(0,16).toString('base64url')
  const amounts = new Map(), owners = new Map(), days = new Set(), proofs = []
  let total = 0, uncertain = 0
  for (const e of events) {
    total = count(total+e.total)
    days.add(e.at.slice(0,10))
    if (!e.stableID) { uncertain += e.total; continue }
    const id = tag([e.tool,e.id])
    const value = tag([e.tool,e.id,e.total,e.input,e.cacheRead,e.cacheWrite,e.output])
    amounts.set(id,e.total)
    if (e.tool==='codex') owners.set(id,e.ownerVerified && !restricted ? e.session:null)
    proofs.push([id,value])
  }
  // Sorting opaque tags removes the original event order. No timestamps or
  // metadata from labels enter either proof. Snapshot mtime stays local.
  proofs.sort(([a],[b])=> a < b ? -1 : a > b ? 1 : 0)
  const incomplete = !sources.length || sources.some(s=>!['ok','empty'].includes(s.status))
  return {mtime,amounts,owners,scope,aggregate:{total,count:events.length,uncertain,
    incomplete,days:[...days].sort(),proofs}}
}

export function validate(a) {
  requirePeer(a && Object.keys(a).sort().join() === 'count,days,incomplete,proofs,total,uncertain')
  requirePeer(count(a.count) <= maxEvents && count(a.uncertain) <= count(a.total) && typeof a.incomplete === 'boolean')
  requirePeer(Array.isArray(a.days) && a.days.length <= a.count && !!a.days.length === !!a.count)
  for (const [i,d] of a.days.entries()) {
    requirePeer(typeof d === 'string' && /^\d{4}-\d\d-\d\d$/.test(d) &&
      Number.isFinite(midnight(d)) && day(midnight(d)) === d && (!i || a.days[i-1]<d))
  }
  requirePeer(Array.isArray(a.proofs) && a.proofs.length <= a.count)
  requirePeer(a.proofs.length !== a.count || a.uncertain === 0)
  requirePeer(a.proofs.length || a.uncertain === a.total)
  for (const [i,p] of a.proofs.entries()) {
    requirePeer(Array.isArray(p) && p.length===2 && p.every(s=>typeof s==='string' && /^[\w-]{22}$/.test(s)) &&
      (!i || a.proofs[i-1][0] < p[0]))
  }
}

// Each pair is explicitly for cumulative snapshots. Even a re-copied old file
// with a newer modification time must not silently replace already seen history.
export function checkHistory(previous,current) {
  if (!previous) return
  const proofs = new Map(current.proofs), days = new Set(current.days)
  // New verified rows must not hide a decrease in unverified usage. There is
  // no evidence that a new ID corresponds to an older unidentified event.
  requirePeer(current.count >= previous.count && current.total >= previous.total &&
    current.uncertain>=previous.uncertain && current.count-current.proofs.length>=previous.count-previous.proofs.length &&
    previous.proofs.every(([id,value])=>proofs.get(id)===value) && previous.days.every(d=>days.has(d)),
    tr('快照较旧、记录有变或覆盖缩小，已保留上次汇总', 'The snapshot is older, records changed or coverage shrank. The previous result was kept.'))
}

// A blank day is not proof of zero use. Report contiguous intervals without
// records through yesterday UTC, including the interval between two syncs.
function device(a,previousSync,now,conflicts) {
  const first = a.days.at(0) ?? null, last = a.days.at(-1) ?? null
  const since = previousSync == null ? first : first ? [first,day(previousSync)].sort()[0] : day(previousSync)
  const gaps = []
  if (since) {
    const today = midnight(day(now))
    let start = midnight(since)
    for (const date of [...a.days,day(now)]) {
      const end = Math.min(midnight(date),today)
      if (start < end) gaps.push({from:day(start),until:day(end)})
      if (end === today) break
      start = end+86400000
    }
  }
  return {total:a.count===0&&a.incomplete?null:a.total,count:a.count,unconfirmedCount:a.count-a.proofs.length+conflicts,
    unconfirmedTotal:conflicts ? null : a.uncertain,firstDay:first,lastDay:last,
    sourceIncomplete:a.incomplete,missingDays:gaps}
}

// Check only matching Codex calls. One tag per exchange prevents the other
// device linking calls by session. No owner or tag enters the durable ledger.
export function confirmOwners(local,remote,key,request,reply,role) {
  const incoming=new Map(remote.proofs)
  const digest=createHmac('sha256',key).update('token-preview/2/shared-codex/')
  let complete=true
  for(const [id,value] of local.aggregate.proofs) {
    if(!local.owners.has(id)||incoming.get(id)!==value) continue
    const owner=local.owners.get(id)
    if(!owner) complete=false
    digest.update(JSON.stringify([id,owner]))
  }
  const shared=digest.digest()
  const tag=side=>createHmac('sha256',key).update('token-preview/2/confirm/')
    .update(JSON.stringify([request,reply,side])).update(shared).digest('base64url')
  const expected=tag(role==='client'?'server':'client')
  return {proof:tag(role),matches(received) {
    requirePeer(typeof received==='string' && /^[A-Za-z0-9_-]{43}$/.test(received))
    return complete && timingSafeEqual(Buffer.from(received),Buffer.from(expected))
  }}
}

export function combine(local,remote,previousSync,now,ownersMatch=false) {
  const own = local.aggregate, incoming = new Map(remote.proofs)
  let overlap = 0, duplicates = 0, conflicts = 0
  for (const [id,value] of own.proofs) {
    if (!incoming.has(id)) continue
    if (incoming.get(id)!==value || !ownersMatch && local.owners?.has(id)) { conflicts++; continue }
    overlap += local.amounts.get(id)
    duplicates++
  }
  requirePeer(overlap <= remote.total-remote.uncertain)
  const unavailable = (own.incomplete&&!own.count)||(remote.incomplete&&!remote.count)
  const verifiedTotal = conflicts||unavailable ? null : count(own.total-own.uncertain + (remote.total-remote.uncertain-overlap))
  const unconfirmed = own.incomplete || remote.incomplete || own.count!==own.proofs.length || remote.count!==remote.proofs.length || conflicts>0
  const a = device(own,previousSync,now,conflicts), b = device(remote,previousSync,now,conflicts)
  return {verification:2,basis:'gross',total:unconfirmed ? null : verifiedTotal,verifiedTotal,duplicates,overlap,conflicts,
    local:a,peer:b,coverageIncomplete:[a,b].some(d=>d.sourceIncomplete || d.missingDays.length>0)}
}
