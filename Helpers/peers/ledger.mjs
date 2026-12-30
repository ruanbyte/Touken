import { t as tr, UserError } from '../language.mjs'
import {createHash,randomBytes} from 'node:crypto'
import {constants,closeSync,fstatSync,lstatSync,mkdirSync,openSync,readFileSync,realpathSync,writeFileSync} from 'node:fs'
import {join,resolve} from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {requirePeer,validate,checkHistory,combine,confirmOwners} from './summary.mjs'

const name = 'peer.sqlite'
const prefix = 'token-preview/pair-v1/'
function privateItem(stat,directory=false) {
  requirePeer(directory ? stat.isDirectory() : stat.isFile() && stat.nlink===1,tr('配对目录和文件不能是链接', 'Pairing folders and files can’t be links.'))
  requirePeer(stat.uid===process.getuid() && !(stat.mode & 0o077),tr('请仅允许本人访问配对目录和文件', 'Restrict access to pairing files and folders to your account.'))
}
function invitation(file) {
  privateItem(lstatSync(file))
  const fd = openSync(file,constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = fstatSync(fd)
    privateItem(stat)
    requirePeer(stat.size===prefix.length+44)
    const text = readFileSync(fd,'utf8')
    requirePeer(text.startsWith(prefix) && text.endsWith('\n'))
    const key = Buffer.from(text.slice(prefix.length,-1),'base64url')
    requirePeer(key.length===32 && prefix+key.toString('base64url')+'\n'===text)
    return key
  } finally { closeSync(fd) }
}
function openStore(state,readOnly=false) {
  const file = join(state,name)
  privateItem(lstatSync(state),true)
  privateItem(lstatSync(file))
  const db = new DatabaseSync(file,{readOnly,allowExtension:false,timeout:2000})
  db.exec('PRAGMA trusted_schema=OFF; PRAGMA secure_delete=ON')
  return db
}

// A state directory is created once for a specific pair and role. Existing
// directories, invitations, and revoked ledgers cannot be reused by accident.
export function pair({state,key,out}) {
  requirePeer(!!key !== !!out)
  const secret = key ? invitation(key) : randomBytes(32)
  mkdirSync(state,{mode:0o700})
  writeFileSync(join(state,name),'',{flag:'wx',mode:0o600})
  const db = openStore(state)
  try {
    db.exec(`CREATE TABLE peer (role TEXT, secret BLOB, sent INTEGER DEFAULT 0, received INTEGER DEFAULT 0,
      mtime REAL, own TEXT, other TEXT, lastSync INTEGER, failed INTEGER, elapsed INTEGER, summary TEXT)`)
    if (out) writeFileSync(out,prefix+secret.toString('base64url')+'\n',{flag:'wx',mode:0o600,flush:true})
    db.prepare('INSERT INTO peer(role,secret) VALUES (?,?)').run(key ? 'client' : 'server',secret)
  } finally { db.close() }
}
function transaction(state,fn,readOnly=false) {
  const db = openStore(state,readOnly)
  try {
    db.exec(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE')
    const result = fn(db)
    db.exec('COMMIT')
    return result
  } finally { db.close() } // rolls back uncommitted work
}

export function activePair(state,role) {
  const db = openStore(state,true)
  try {
    const row = db.prepare('SELECT role,secret,sent FROM peer').get()
    requirePeer(row?.secret?.length===32,tr('尚未配对或配对已解除', 'No active pairing.'))
    requirePeer(row.role===role,tr('配对角色不符，请在发起配对的设备上启动接收', 'Wrong device role. Start the listener on the device that created the pairing.'))
    return row
  } finally { db.close() }
}

export function secretFor(state,role) { return activePair(state,role).secret }

function clearPair(db) {
  db.exec('UPDATE peer SET secret=NULL,own=NULL,other=NULL,summary=NULL,mtime=NULL,lastSync=NULL,failed=NULL,elapsed=NULL')
}

export function revoke(state) {
  transaction(state,clearPair)
}

export function status(state) {
  const db = openStore(state,true)
  try { return readStatus(db) }
  finally { db.close() }
}

function readStatus(db) {
  const r = db.prepare('SELECT role,secret IS NOT NULL AS paired,lastSync,failed,elapsed,summary FROM peer').get()
  if (!r?.paired) return {paired:false}
  const ago = t => t==null ? null : Math.max(0,Date.now()-t)
  const summary=JSON.parse(r.summary)
  // A v1 intersection cannot be verified from the saved opaque tags.
  // Keep both local totals and the pair until the next successful exchange.
  if(summary && summary.verification!==2 && summary.duplicates>0)
    Object.assign(summary,{needsResync:true,total:null,verifiedTotal:null,overlap:null,duplicates:null})
  return {paired:true,role:r.role,connection:r.failed!=null?'sync-failed':r.lastSync!=null?'last-sync':'never',
    lastSync:r.lastSync==null ? null : new Date(r.lastSync).toISOString(),sinceSyncMs:ago(r.lastSync),
    failedForMs:ago(r.failed),previousSyncIntervalMs:r.elapsed,summary}
}

// Ignore ordinary writes to the ledger. Bind both filesystem objects so
// neither a copied database nor a moved file in a new directory is trusted.
function storeIdentity(state) {
  const dir=lstatSync(state,{bigint:true}), file=lstatSync(join(state,name),{bigint:true})
  requirePeer(dir.isDirectory() && file.isFile() && file.nlink===1n)
  return [realpathSync(state),dir.dev,dir.ino,dir.birthtimeNs,file.dev,file.ino,file.birthtimeNs].join('\0')
}

function pairIdentity(db,store) {
  const rows=db.prepare('SELECT role,secret FROM peer LIMIT 2').all()
  try {
    requirePeer(rows.length===1)
    const {role,secret}=rows[0]
    if (secret===null) return undefined
    requirePeer((role==='server'||role==='client') && secret instanceof Uint8Array && secret.length===32)
    return createHash('sha256').update('token-preview/view-v1\0').update(store).update('\0'+role).update(secret).digest('hex')
  } finally {
    for (const {secret} of rows) if (secret instanceof Uint8Array) secret.fill(0)
  }
}

export function openPairView(state,manage=false) {
  requirePeer(typeof state==='string' && state.length>0,tr('无法读取配对目录。', 'Can’t read the pairing folder.'))
  const directory=resolve(state)
  let store,identity
  function access(write,operation) {
    try {
      const observed=storeIdentity(directory)
      store ??= observed
      requirePeer(observed===store)
      return transaction(directory,db=>{
        requirePeer(storeIdentity(directory)===store)
        const result=operation(db,pairIdentity(db,store))
        requirePeer(storeIdentity(directory)===store)
        return result
      },!write)
    } catch { throw new UserError(tr('配对已改变或无法读取，请重新打开。', 'The pairing changed or can’t be read. Reopen it.')) }
  }
  identity=access(false,(_,current)=>current)
  function inspect(write) {
    if (!identity) return {paired:false}
    const result=access(write,(db,current)=>{
      if (!current) return {paired:false}
      requirePeer(current===identity)
      if (write) clearPair(db)
      const snapshot=readStatus(db)
      requirePeer(snapshot.paired===!write)
      return snapshot
    })
    if (!result.paired) identity=undefined
    return result
  }
  const view={status:()=>inspect(false)}
  if (manage===true) view.revoke=()=>inspect(true)
  // Only the native helper needs this binding across invocations.
  return Object.freeze(Object.defineProperty(view,'identity',{get:()=>identity}))
}

export function failed(state,key,sequence) {
  transaction(state,db=>db.prepare('UPDATE peer SET failed=coalesce(failed,?) WHERE sent=? AND secret=?')
    .run(Date.now(),sequence,key))
}

// Queueing an outbound message and revoking locally are mutually exclusive.
// Only queue; never wait for network I/O while holding the ledger lock.
export function sendIfCurrent(state,key,sequence,queue) {
  transaction(state,db=>{
    requirePeer(db.prepare('SELECT 1 FROM peer WHERE secret=? AND sent=?').get(key,sequence),tr('配对已解除或已有更新的同步', 'The pairing ended or a newer sync is available.'))
    queue()
  })
}

function next(db,role,key,local) {
  const row = db.prepare('SELECT * FROM peer WHERE role=? AND secret=?').get(role,key)
  requirePeer(row,tr('配对已解除', 'Unpaired'))
  requirePeer(row.mtime==null || local.mtime>=row.mtime,tr('不能使用更早的快照', 'Choose a more recent snapshot.'))
  checkHistory(JSON.parse(row.own),local.aggregate)
  return row
}

export function checkSnapshot(state,role,key,local) {
  const db = openStore(state,true)
  try { next(db,role,key,local) }
  finally { db.close() }
}

// Persist the send counter *before* a connection attempt. Losing a reply or
// racing two clients cannot cause a sent sequence to be reused on restart.
export function reserve(state,key,local) {
  return transaction(state,db=>{
    next(db,'client',key,local)
    return db.prepare('UPDATE peer SET sent=sent+1 RETURNING sent').get().sent
  })
}

export function accept(state,key,local,packet,request=null) {
  requirePeer(packet && Object.keys(packet).sort().join()==='aggregate,seq' && Number.isSafeInteger(packet.seq))
  validate(packet.aggregate)
  const server = request==null, role=server?'server':'client'
  const seq=transaction(state,db=>{
    const row = next(db,role,key,local)
    requirePeer(packet.seq>row.received && (server || row.sent===request),tr('已忽略重复或乱序的汇总', 'Ignored a duplicate or out-of-order sync.'))
    checkHistory(JSON.parse(row.other),packet.aggregate)
    // Reserve both directions before replying, even if the peer drops the
    // connection during confirmation. Do not replace the last good summary.
    db.prepare('UPDATE peer SET sent=sent+?,received=?').run(Number(server),packet.seq)
    return row.sent + Number(server)
  })
  const owners=confirmOwners(local,packet.aggregate,key,request??packet.seq,server?seq:packet.seq,role)
  let pending=true
  return {seq,proof:owners.proof,finish(proof) {
    requirePeer(pending)
    pending=false
    const verified=owners.matches(proof)
    transaction(state,db=>{
      const row=next(db,role,key,local)
      requirePeer(row.sent===seq && row.received===packet.seq,tr('配对已解除或已有更新的同步', 'The pairing ended or a newer sync is available.'))
      const now=Date.now()
      const summary=combine(local,packet.aggregate,row.lastSync,now,verified)
      db.prepare(`UPDATE peer SET mtime=?,own=?,other=?,lastSync=?,failed=NULL,elapsed=?,summary=?`)
        .run(local.mtime,JSON.stringify(local.aggregate),JSON.stringify(packet.aggregate),now,
          row.lastSync==null ? null : Math.max(0,now-row.lastSync),JSON.stringify(summary))
    })
  }}
}
