import { t as tr, UserError } from '../language.mjs'
import {constants,createHmac} from 'node:crypto'
import {isIPv4} from 'node:net'
import {connect,createServer} from 'node:tls'
import {parseArgs} from 'node:util'
import {once} from 'node:events'
import {watch} from 'node:fs'
import {setTimeout as sleep} from 'node:timers/promises'
import {checkHistory,prepare,requirePeer} from './summary.mjs'
import {accept,activePair,checkSnapshot,failed,pair,reserve,revoke,secretFor,sendIfCurrent,status} from './ledger.mjs'

// The invitation and saved aggregate stay compatible. Both endpoints must
// understand the extra confirmation round before either sends a snapshot.
const identity = 'token-preview/2'
const tls = {minVersion:'TLSv1.3',maxVersion:'TLSv1.3',ciphers:'TLS_AES_128_GCM_SHA256',
  secureOptions:constants.SSL_OP_NO_TICKET}
const psk = secret => createHmac('sha256',secret).update(identity+'/transport').digest()
const maxBytes = 16*1024*1024
const timeout = 15000

export function privateIP(host) {
  if (!isIPv4(host)) return false
  const [a,b] = host.split('.').map(Number)
  return a===127 || a===10 || (a===172 && b>=16 && b<=31) || (a===192 && b===168)
}
export function address(host,port,listen=false) {
  requirePeer(privateIP(host),tr('请指定私网 IPv4 或回环地址', 'Enter a private IPv4 or loopback address.'))
  requirePeer(Number.isInteger(port) && (port>0 || (listen && port===0)) && port<=65535,tr('端口无效', 'Invalid port.'))
  return {host,port}
}
function limit(socket) {
  const timer = setTimeout(()=>socket.destroy(new Error(tr('连接超时', 'The connection timed out.'))),timeout)
  socket.on('error',()=>{}).once('close',()=>clearTimeout(timer))
}

// Each side sends one aggregate and one fixed-size ownership confirmation.
function encode(packet) {
  const bytes = Buffer.from(JSON.stringify(packet)+'\n')
  requirePeer(bytes.length<=maxBytes,tr('配对数据过大', 'Pairing data is too large.'))
  return bytes
}
async function receive(socket,limitBytes=maxBytes) {
  let length = 0
  const parts = []
  for await (const part of socket.iterator({destroyOnReturn:false})) {
    length += part.length
    requirePeer(length<=limitBytes)
    parts.push(part)
    if (part.at(-1)===10) return JSON.parse(Buffer.concat(parts,length))
  }
  throw new UserError(tr('对端拒绝了本次同步', 'The other device declined this sync.'))
}

function current(state,role,key) {
  const row = activePair(state,role)
  requirePeer(Buffer.from(key).equals(row.secret),tr('配对已更换，请重新确认', 'Pairing changed. Confirm again.'))
  return row.sent
}

// Recheck at the point of transmission as well as during idle periods. File
// notifications may be coalesced or lost when replacing a directory.
function monitor(state,role,key,stop) {
  const check = ()=>{
    try { current(state,role,key) }
    catch { stop() }
  }
  const watcher = watch(state,{persistent:false},check)
  watcher.on('error',stop)
  const timer = setInterval(check,5000).unref()
  return ()=>{ clearInterval(timer); watcher.close() }
}

function continuousReader(file,key) {
  // The ledger only advances on a successful exchange. Also retain the
  // initial scope and cumulative proofs while waiting for a first connection.
  let initial
  return async ()=>{
    const local = await prepare(file,key,{follow:true,scope:initial?.scope})
    const {scope,mtime,aggregate} = local
    if (!initial) initial = {scope,mtime,aggregate}
    else {
      requirePeer(mtime>=initial.mtime,tr('不能使用比启动时更早的快照', 'Choose a snapshot at least as recent as the one used at startup.'))
      checkHistory(initial.aggregate,aggregate)
    }
    return local
  }
}

export async function servePeer({state,file,host,port=47382,follow=false},single) {
  // No wildcard bind, DNS, discovery, anonymous TLS or certificate fallback.
  const bind = address(host,port,true)
  const key = secretFor(state,'server')
  const reload = follow && continuousReader(file,key)
  const initial = single?.local ?? (follow ? null : await prepare(file,key))
  single?.check()
  checkSnapshot(state,'server',key,initial ?? await reload())
  const authenticated = new WeakSet()
  let refreshing = false
  const server = createServer({...tls,handshakeTimeout:5000,
    pskCallback(socket,id) {
      if (id!==identity || !privateIP(socket.remoteAddress)) return null
      try {
        single?.check()
        const current = secretFor(state,'server')
        if (!Buffer.from(key).equals(current)) return null
        authenticated.add(socket)
        return psk(current)
      } catch { return null }
    }
  },async socket=>{
    limit(socket)
    if (!authenticated.has(socket) || !socket.isSessionReused()) return socket.destroy()
    let sent
    try {
      // Never expose an error or a local snapshot before the peer is authenticated
      // and its request has been validated and committed.
      const packet = await receive(socket)
      if (!server.listening || refreshing) return socket.destroy()
      single?.check()
      sent = current(state,'server',key)
      refreshing = true
      try {
        const local = initial ?? await reload()
        requirePeer(server.listening && !socket.destroyed)
        const reply = accept(state,key,local,packet)
        sent=reply.seq
        const bytes = encode({seq:sent,aggregate:local.aggregate})
        sendIfCurrent(state,key,sent,()=>{single?.check(); socket.write(bytes)})
        const proof=await receive(socket,64)
        single?.check()
        requirePeer(server.listening && !socket.destroyed)
        reply.finish(proof)
        sendIfCurrent(state,key,sent,()=>{
          single?.check()
          socket.end(encode(reply.proof),single?.synced)
        })
        if (single) server.close()
      } finally { refreshing = false }
    } catch {
      socket.destroy()
      if (sent!=null) {
        try { single?.check(); failed(state,key,sent) } catch { /* ledger unavailable */ }
        single?.failed()
      }
    }
  })
  server.maxConnections = 4
  // The one-shot helper monitors its pinned directory and ledger itself.
  const cleanup = single ? ()=>{} : monitor(state,'server',key,()=>server.close())
  server.once('close',()=>{ cleanup(); key.fill(0) })
  try {
    server.listen(bind)
    await once(server,'listening')
  } catch (error) {
    cleanup()
    throw error
  }
  return server
}

export async function syncPeer({state,file,host,port=47382},single) {
  const target = address(host,port)
  const key = secretFor(state,'client')
  try { return await exchange(state,key,target,()=>single?.local ?? prepare(file,key),single?.signal,single?.check) }
  finally { key.fill(0) }
}

async function exchange(state,key,target,read,signal,ensure) {
  let seq = current(state,'client',key)
  let socket
  try {
    const local = await read()
    signal?.throwIfAborted()
    ensure?.()
    seq = reserve(state,key,local)
    socket = connect({...tls,...target,signal,ca:[],rejectUnauthorized:true,pskCallback:()=>({psk:psk(key),identity})})
    limit(socket)
    await once(socket,'secureConnect',{signal:AbortSignal.timeout(timeout)})
    // TLS 1.3 reports external PSK handshakes as session reuse. No session
    // supplied, no trust anchors, and a certificate-based peer must be rejected.
    requirePeer(socket.authorized && socket.isSessionReused() && !socket.getPeerX509Certificate())
    const bytes = encode({seq,aggregate:local.aggregate})
    signal?.throwIfAborted()
    sendIfCurrent(state,key,seq,()=>{ensure?.(); socket.write(bytes)})
    const response = await receive(socket)
    signal?.throwIfAborted()
    ensure?.()
    const check=accept(state,key,local,response,seq)
    sendIfCurrent(state,key,seq,()=>{ensure?.(); socket.write(encode(check.proof))})
    const proof=await receive(socket,64)
    signal?.throwIfAborted()
    ensure?.()
    check.finish(proof)
    return status(state)
  } catch (error) {
    signal?.throwIfAborted()
    ensure?.()
    failed(state,key,seq)
    if (!socket) throw error
    throw new UserError(tr('同步失败，已保留上次结果。请确认两端都已更新，再检查连接、配对和快照。', 'Sync failed. The previous result is safe. Update both devices, then check the connection, pairing and snapshots.'))
  } finally { socket?.destroy() }
}

// One foreground loop. No persisted path, destination, schedule or daemon.
