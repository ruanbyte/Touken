// One transaction protocol for project models and user-level retention.
// No session logs, provider requests or paths inferred from history.
import { closeSync, constants, fchmodSync, fstatSync, fsyncSync, linkSync, lstatSync, mkdirSync,
  openSync, readSync, realpathSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { createHash, randomUUID } from 'node:crypto'
import { isAbsolute, join, parse, sep } from 'node:path'
import { changeModel, readSettings, validModel, changeRetention, readRetention, validDays } from './settings.mjs'
import { acquireSettings, settingsBusy } from '../claude/lock.mjs'

const limit = 1024 * 1024
const hash = bytes => createHash('sha256').update(bytes).digest('hex')
const digest = value => hash(JSON.stringify(value))
const stat = path => lstatSync(path, { bigint:true, throwIfNoEntry:false })
const id = s => s && [s.dev,s.ino,s.mode].join(':')
const identity = stamp => stamp.split(':',2).join(':')
const version = s => s && [id(s),s.size,s.mtimeNs,s.ctimeNs].join(':')
class Refused extends Error {}
function check(ok, state = 'unsafe') { if (!ok) throw new Refused(state) }

function verify(s, directory, privateOnly) {
  check(directory ? s?.isDirectory() : s?.isFile() && s.nlink === 1n)
  {
    const mode = Number(s.mode), required = directory ? 0o700 : 0o600
    check(Number(s.uid) === process.getuid() && !(mode & (privateOnly ? 0o077 : 0o022)) &&
      (mode & required) === required && !(mode & 0o7000))
  }
}

function folder(path, privateOnly = false) {
  const entry = stat(path)
  if (entry) verify(entry,true,privateOnly)
  return id(entry) ?? null
}

function canonical(path) {
  check(typeof path === 'string' && isAbsolute(path) && !/[\p{Cc}\p{Cf}]/u.test(path), 'invalid')
  let parent = parse(path).root
  for (const part of path.slice(parent.length).split(sep).filter(Boolean)) {
    check(part !== '.' && part !== '..')
    parent = join(parent,part)
    // macOS exposes its temporary directories through root-owned aliases.
    if (process.platform === 'darwin' && ['/tmp','/var'].includes(parent)) parent = '/private' + parent
    check(stat(parent)?.isDirectory())
  }
  const full = realpathSync.native(parent)
  check(full !== parse(full).root && folder(full))
  return full
}

function paths(home, directory, scope) {
  home = canonical(home)
  const project = canonical(directory), root = join(home,'.token-preview')
  const sameCase = path => path
  check(folder(home) !== folder(project) && sameCase(project) !== sameCase(root) &&
    !sameCase(project).startsWith(sameCase(root + sep)))
  const config = join(project,'.claude')
  const target = join(config,scope === 'local' ? 'settings.local.json' : 'settings.json')
  const vault = join(root,'model-defaults')
  const key = hash(target)
  return { home,project,config,target,root,vault,key,record:join(vault,key + '.json'),
    field:'model',read:bytes => readSettings(bytes).model,change:changeModel,valid:validModel,
    protection:join(root,'protect-project-' + hash(target)) }
}

function retentionPaths(home, custom) {
  home = canonical(home)
  const root = join(home,'.token-preview'), standard = join(home,'.claude')
  const config = custom === undefined || custom === standard ? standard : canonical(custom)
  const vault = join(root,'retention'), target = join(config,'settings.json')
  const normalize = s => s
  check(normalize(config) !== normalize(root) && !normalize(config).startsWith(normalize(root + sep)) &&
    normalize(config) !== normalize(home))
  const key = hash(normalize(target))
  return { home,project:home,config,target,root,vault,key,record:join(vault,key + '.json'),
    field:'days',read:readRetention,change:changeRetention,valid:value => value === null || validDays(value) }
}

function read(path, privateOnly = false) {
  const s = stat(path)
  if (!s) return { bytes:null, stamp:null, mode:null, sum:null }
  verify(s,false,privateOnly)
  check(Number(s.size) <= (privateOnly ? limit * 2 : limit), privateOnly ? 'damaged' : 'invalidSettings')
  const fd = openSync(path,constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const current = () => {
      const file = fstatSync(fd,{bigint:true})
      verify(file,false,privateOnly)
      check(version(file) === version(s),'changed')
    }
    current()
    const bytes = Buffer.alloc(Number(s.size))
    let n = 0
    while (n < bytes.length) {
      const count = readSync(fd,bytes,n,bytes.length - n)
      check(count,'changed')
      n += count
    }
    current()
    const sum = hash(bytes)
    return { bytes,stamp:digest([sum,version(s)]),mode:Number(s.mode) & 0o777,sum }
  } finally { closeSync(fd) }
}

// Flush the backup before publishing it. Use an exclusive link for a missing
// destination so that creating a file after the preview cannot overwrite it.
function replace(file, expected, bytes, mode, beforeWrite, published = () => {}) {
  const tmp = file + '.' + randomUUID()
  let created = false
  try {
    if (bytes !== null) {
      const fd = openSync(tmp,'wx',0o600)
      created = true
      try {
        writeFileSync(fd,bytes)
        fchmodSync(fd,mode)
        fsyncSync(fd)
      } finally { closeSync(fd) }
    }
    beforeWrite()
    if (bytes === null) unlinkSync(file)
    else if (expected === null) linkSync(tmp,file)
    else renameSync(tmp,file)
    published()
  } finally {
    if (created && stat(tmp)) unlinkSync(tmp)
  }
  {
    const fd = openSync(parse(file).dir,constants.O_RDONLY | constants.O_DIRECTORY)
    try { fsyncSync(fd) } finally { closeSync(fd) }
  }
}

function journal(key, record, current) {
  if (!record.bytes) return { key,active:null,history:[] }
  try {
    const { payload, checksum } = JSON.parse(record.bytes)
    check(checksum === digest(payload) && payload.key === key && Array.isArray(payload.history))
    // An interruption between the two atomic replacements can leave a
    // prepared entry. Only resolve it if the exact old or new state remains.
    const op = payload.pending
    if (op) {
      if (current.sum === op.to) return finalize(payload)
      check(current.sum === op.from)
      if (op.action === 'apply') payload.active = null
      delete payload.pending
    }
    return payload
  } catch { throw new Refused('damaged') }
}

function finalize({key,active,history,pending}) {
  const { action,at } = pending
  return { key,active:action === 'apply' ? active : null,history:[...history,{action,at}].slice(-20) }
}

function backup(p, active) {
  try {
    const bytes = active.backup === null ? null : Buffer.from(active.backup,'base64')
    check(p.valid(active[p.field]) && new Date(active.at).toISOString() === active.at &&
      hash(p.change(bytes,active[p.field])) === active.installed)
    return { bytes,value:p.read(bytes) }
  } catch { throw new Refused('damaged') }
}

function snapshot(p, locked) {
  const root = folder(p.root,true)
  if (root && !locked) check(!settingsBusy(p.root),'busy')
  if (root) folder(p.vault,true)
  const config = folder(p.config), file = read(p.target), record = read(p.record,true)
  const data = journal(p.key,record,file)
  return { config,file,record,data,project:folder(p.project),home:folder(p.home) }
}

function plan(p, scope, action, desired, locked = false) {
  const s = snapshot(p,locked), {file,data:{active}} = s
  const before = p.read(file.bytes)
  const original = active && backup(p,active)
  const info = { scope,before,after:original?.value ?? null,missing:file.bytes === null,
    active:Boolean(active),merge:Boolean(active && (file.sum !== active.installed || file.mode !== active.mode)) }
  if (active) info.appliedAt = active.at
  const done = state => ({ result:{state,...info} })
  if (active && active.project !== identity(s.project)) return done('conflict')
  if (active && (active[p.field] !== before || file.bytes === null)) {
    if (action === 'status') info[p.field === 'days' ? 'installedDays' : 'installedModel'] = active[p.field]
    return done('conflict')
  }
  // The quota and guard receipts verify every byte of the global file.
  // Do not invalidate their uninstall path by changing it underneath them.
  if (p.field === 'days' && (stat(join(p.root,'claude-setup')) || stat(join(p.root,'protect-global'))))
    return done('blocked')
  if (action === 'status') return done(active ? 'applied' : 'idle')
  const undo = action === 'preview-undo' || action === 'undo'
  if (undo && !active) return done('idle')
  if ((!undo && active) || (scope === 'local' && stat(p.protection))) return done('conflict')
  if (!undo) info.after = desired
  if (p.field === 'days') info.shortens = (info.after ?? 30) < (before ?? 30)
  if (info.after === before) return done('unchanged')
  const bytes = undo && !info.merge ? original.bytes : p.change(file.bytes,info.after)
  if (undo) info.removeFile = bytes === null
  const confirm = digest([p.field === 'days' ? 'retention/v1' : 'model-default/v1',undo ? 'undo' : 'apply',p.key,p.target,p.home,s.home,
    s.project,s.config,file.stamp,s.record.stamp,info.after,bytes && hash(bytes)])
  return { ...s,bytes,result:{state:undo ? 'undoPreview' : 'preview',...info,confirm} }
}

function ensure(path) {
  if (folder(path,true)) return
  try { mkdirSync(path,{mode:0o700}) }
  catch (e) { if (e.code !== 'EEXIST') throw e }
  check(folder(path,true))
}

function commit(p, scope, action, desired, confirm) {
  const s = plan(p,scope,action,desired,true)
  check(confirm === s.result.confirm,'changed')
  const { file,bytes,record,result } = s
  ensure(p.vault)
  const vault = folder(p.vault,true), at = new Date().toISOString()
  const mode = file.mode ?? 0o600, to = bytes && hash(bytes)
  const active = s.data.active ?? { at,[p.field]:desired,mode:mode,project:identity(s.project),
    installed:to,backup:file.bytes?.toString('base64') ?? null }
  const prepared = { ...s.data,active,pending:{action,at,from:file.sum,to} }
  let stamp = record.stamp, config = s.config
  function verifyFiles() {
    check(canonical(p.home) === p.home && canonical(p.project) === p.project &&
      folder(p.home) === s.home && folder(p.project) === s.project &&
      folder(p.root,true) && folder(p.vault,true) === vault && folder(p.config) === config &&
      read(p.record,true).stamp === stamp,'changed')
    return read(p.target)
  }
  function save(payload, checkTarget) {
    const encoded = Buffer.from(JSON.stringify({payload,checksum:digest(payload)}))
    replace(p.record,stamp,encoded,0o600,() => check(checkTarget(verifyFiles()),'changed'))
    const saved = read(p.record,true)
    check(saved.bytes?.equals(encoded),'damaged')
    stamp = saved.stamp
  }
  const unchanged = current => file.stamp === current.stamp
  save(prepared,unchanged)
  let published = false
  try {
    if (!config) {
      mkdirSync(p.config,{mode:0o700})
      config = folder(p.config)
      check(config)
    }
    const verifyTarget = () => check(unchanged(verifyFiles()),'changed')
    verifyTarget()
    replace(p.target,file.stamp,bytes,mode,verifyTarget,() => { published = true })
  } catch (error) {
    // The user's editor may save while the backup is being flushed. If we
    // know we never published, roll back our own still-intact journal only.
    if (!published) replace(p.record,stamp,record.bytes,0o600,verifyFiles)
    throw error
  }
  // Publication succeeded. An editor saving just afterwards must not strand
  // a pending journal. Preserve their changes and recheck the requested field.
  save(finalize(prepared),() => true)
  const current = verifyFiles()
  check(p.read(current.bytes) === result.after,'changed')
  const { confirm:unused, ...fields } = result
  return { ...fields,state:action === 'apply' ? 'applied' : 'undone',active:action === 'apply',appliedAt:active.at }
}

// The caller gets only bounded, validated scalars. Neither exception text nor
// configuration contents (including backup data) can cross this boundary.
export async function modelDefaults(options) { return transaction(options,false) }
export async function retentionSettings(options) { return transaction(options,true) }
function transaction(options,retention) {
  const { action,home,directory,config,model,days,confirm,acceptShorter } = options ?? {}
  const scope = retention ? 'user' : options?.scope ?? 'local'
  const desired = retention ? days : model
  try {
    const write = action === 'apply' || action === 'undo'
    check((retention || ['local','project'].includes(scope)) &&
      ['status','preview','apply','preview-undo','undo'].includes(action) &&
      (action === 'preview' || action === 'apply' ?
        (retention ? days === null || validDays(days) : validModel(model)) : desired === undefined) &&
      (acceptShorter === undefined || retention && write && acceptShorter === true) &&
      (write ? typeof confirm === 'string' && /^[0-9a-f]{64}$/.test(confirm) : confirm == null),'invalid')
    const p = retention ? retentionPaths(home,config) : paths(home,directory,scope)
    const { result } = plan(p,scope,action,desired)
    if (!write) return result
    check(result.confirm === confirm,'changed')
    if (retention && result.shortens) check(acceptShorter === true,'shorter')
    else check(acceptShorter === undefined,'invalid')
    ensure(p.root)
    const release = acquireSettings(p.root)
    check(release,'busy')
    try { return commit(p,scope,action,desired,confirm) }
    finally { release() }
  } catch (e) {
    const state = e instanceof Refused ? e.message :
      e.message === 'invalidSettings' ? 'invalidSettings' : 'runtime'
    return { state,scope:retention ? 'user' : scope === 'project' ? scope : 'local',before:null,after:null }
  }
}
