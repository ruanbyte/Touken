import { t as tr, unit, UserError, language } from '../language.mjs'
import { closeSync, fchmodSync, fsyncSync, linkSync, mkdirSync, openSync, readFileSync, readdirSync,
  renameSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { directory, paths, read, stat } from '../claude/collector.mjs'
import { inspectGlobal, installedPeer, members, sharedStatus, withSettingsLock } from '../claude/index.mjs'
import { settingsBusy } from '../claude/lock.mjs'
import { allow, hash, initial, transaction } from './runner.mjs'


const max = 1024 * 1024
const events = ['PreToolUse', 'PostToolUse', 'PostToolUseFailure']
const digest = value => hash(JSON.stringify(value))
const check = (ok, message, state) => { if (!ok) throw Object.assign(new UserError(message), {state}) }
const object = v => v !== null && typeof v === 'object' && !Array.isArray(v)
const quote = s => "'" + s.replaceAll("'", "'\\''") + "'"
const code = (action, receipt) => digest([action, receipt])

function parse(bytes) {
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)) }
  catch { check(false, tr('请先检查配置是否为有效的 UTF-8 JSON', 'Check that the settings file contains valid UTF-8 JSON.'),'invalidSettings') }
}

function adding(before, config, script, policy) {
  const raw = before?.bytes.toString('utf8') ?? '{\n}\n'
  const root = raw.indexOf('{'), fields = members(raw, root)
  const key = digest(policy), changes = [], top = {}, additions = {}
  const hooks = fields.has('hooks') ? config.hooks : {}
  check(object(hooks), tr('现有 hooks 格式不兼容，未修改', 'The current hooks format isn’t supported. Settings unchanged.'),'invalidSettings')
  const at = fields.get('hooks'), entries = at == null ? new Map() : members(raw, at)
  // No project-controlled Node preloads may run before we read the hook input.
  // Project-scoped runners still need CLAUDE_PROJECT_DIR for scope checks.
  // Keep the entire command in one string. Older clients ignoring args
  // must never execute a bare env (which would print inherited secrets).
  const env = policy.scope === 'global' ? '/usr/bin/env -i PATH=/usr/bin:/bin ' :
    '/usr/bin/env -u NODE_OPTIONS -u NODE_PATH '
  const command = event => env + 'TOUKEN_LANGUAGE=' + language() + ' ' + [process.execPath, script, event, key].map(quote).join(' ')
  for (const event of events) {
    const group = { hooks: [{ type: 'command', command: command(event), timeout: 3, onFailure: 'continue' }] }
    if (entries.has(event)) {
      check(Array.isArray(hooks[event]), tr('现有钩子格式不兼容，未修改', 'The current hooks format isn’t supported. Settings unchanged.'),'invalidSettings')
      changes.push([entries.get(event) + 1, JSON.stringify(group) + (hooks[event].length ? ',' : '')])
    } else additions[event] = [group]
  }
  function addFields(index, count, value) {
    if (Object.keys(value).length)
      changes.push([index + 1, JSON.stringify(value).slice(1, -1) + (count ? ',' : '')])
  }
  if (at == null) top.hooks = additions
  else addFields(at, entries.size, additions)
  if (policy.cap && !fields.has('statusLine')) top.statusLine = { type: 'command', command: command('context') }
  addFields(root, fields.size, top)
  let result = raw
  for (const [index, insertion] of changes.sort((a, b) => b[0] - a[0]))
    result = result.slice(0, index) + insertion + result.slice(index)
  const after = Buffer.from(result)
  check(after.length <= max && events.every(e => parse(after).hooks[e][0].hooks[0].command === command(e)),
    tr('接入后的配置过大或不兼容', 'The updated settings would be too large or incompatible.'))
  return after
}

function location(scope) {
  const { home, root, config: global, globalProtection } = paths()
  check(!process.env.CLAUDE_CONFIG_DIR || process.env.CLAUDE_CONFIG_DIR === global,
    tr('暂不支持自定义 Claude 配置目录', 'Custom Claude configuration folders aren’t supported.'),'custom')
  const project = scope === 'project', base = project ? process.cwd() : home
  const config = join(base, '.claude')
  const target = join(config, project ? 'settings.local.json' : 'settings.json')
  const setup = project ? join(root, 'protect-project-' + hash(target)) : globalProtection
  return { root, base, config, target, global, setup, scope, globalProtection, script: join(setup, 'runner.mjs'),
    record: join(setup, 'receipt.json'), backup: join(setup, 'settings.backup'), state: join(setup, 'state.json') }
}
function current(p) {
  check(directory(p.base, false), tr('请检查用户或项目目录', 'Check your home or project folder.'))
  return directory(p.config, false) ? read(p.target, max, false) : null
}
function checkScope(p) {
  check(p.scope === 'global' ? !readdirSync(p.root).some(s => s.startsWith('protect-project-')) :
    !stat(p.globalProtection), tr('项目和全局规则不能叠加，请先撤销另一范围的保护', 'Project and global rules can’t overlap. Turn off protection in the other scope first.'),'restricted')
}
function plan(p, options) {
  if (directory(p.root)) {
    check(!stat(p.setup), tr('该范围已接入，请先核验或撤销', 'Protection is already set up here. Verify or undo it first.'),'changed')
    checkScope(p)
  }
  check(!/[\p{Cc}\p{Cf}]|\$\{/u.test(p.script + process.execPath), tr('命令路径不兼容，未修改', 'This command path isn’t supported. Settings unchanged.'))
  const before = current(p)
  const config = before ? parse(before.bytes) : {}
  const peer = p.scope === 'global' ? installedPeer('protect',before) : null
  const related = [config]
  if (p.scope === 'project') {
    for (const dir of new Set([p.config, p.global])) {
      const file = directory(dir, false) && read(join(dir, 'settings.json'), max, false)
      if (file) related.push(parse(file.bytes))
    }
  }
  for (const settings of related) {
    check(object(settings),tr('现有配置无效', 'The current settings are invalid.'),'invalidSettings')
    check(!settings.disableAllHooks && !settings.allowManagedHooksOnly,
      tr('现有配置禁止接入用户钩子', 'These settings prevent user hooks.'),'restricted')
    check(!options.cap || peer || !Object.hasOwn(settings, 'statusLine'),
      tr('已有状态栏，无法接入上下文上限。去掉 --max-context 后仍可使用其他规则。', 'The existing status line prevents context limits. Omit --max-context to use the other rules.'),'custom')
  }
  const script = readFileSync(new URL('./runner.mjs', import.meta.url))
  const policy = { version: 1, scope: p.scope, target: hash(p.target), ...options, script: hash(script) }
  const combined = options.cap && peer ? sharedStatus(before, policy, peer) : null
  const after = adding(combined ?? before, config, p.script, policy)
  if (combined) check(parse(after).statusLine.command === combined.command,tr('状态栏合并失败', 'Couldn’t combine the status lines.'))
  const receipt = { policy, before: before ? hash(before.bytes) : null, mode: before?.mode ?? null,
    after: hash(after), parent:peer?.identity }
  return { before, after, script, receipt }
}

function save(file, bytes, mode = 0o600) {
  const fd = openSync(file, 'wx', 0o600)
  try {
    try { writeFileSync(fd, bytes); fchmodSync(fd, mode); fsyncSync(fd) } finally { closeSync(fd) }
  } catch (error) { unlinkSync(file); throw error }
}
function unchanged(p, expected) {
  const actual = current(p)
  check(expected ? actual && expected.mode === actual.mode && expected.bytes.equals(actual.bytes) : !actual,
    tr('设置已变动，已停止覆盖。请核对现有文件和备份。', 'Settings changed. Check the file and backup before making further changes.'),'changed')
}
function replace(p, expected, bytes, mode = 0o600) {
  const temp = p.target + '.' + randomUUID()
  save(temp, bytes, mode)
  try {
    unchanged(p, expected)
    if (expected) renameSync(temp, p.target)
    else linkSync(temp, p.target)
  } finally { if (stat(temp)) unlinkSync(temp) }
}

function inspect(p,recovery=false) {
  if (p.scope === 'global') return inspectGlobal('protect',recovery)
  check(directory(p.root) && directory(p.setup), tr('该范围尚未接入', 'Protection isn’t set up in this scope.'))
  const record = read(p.record, 2048), backup = read(p.backup, max), script = read(p.script, max)
  const { receipt, checksum } = record ? parse(record.bytes) : {}
  check(receipt && digest(receipt) === checksum && receipt.policy?.target === hash(p.target) &&
    receipt.policy.scope === p.scope && backup && (receipt.before === null ?
      !backup.bytes.length && receipt.mode === null : receipt.before === hash(backup.bytes)) &&
    (!script || receipt.policy.script === hash(script.bytes)), tr('备份、接入记录或脚本已变动，已停止覆盖', 'The backup, connection record or script changed. Nothing was overwritten.'))
  const installed = current(p)
  check(installed && installed.mode === 0o600 && hash(installed.bytes) === receipt.after,
    tr('接入后设置已变动，已保留当前设置和备份。请先核对后续编辑。', 'Settings changed after setup. Review the later edits. Both the current file and backup were kept.'))
  return { receipt, backup, installed, script, record }
}
function summary(policy) {
  return (policy.scope === 'global' ? tr('所有项目', 'All projects') : tr('当前项目', 'This project')) + ' · ' +
    (policy.block ? tr('自动拦截', 'Block automatically') : tr('只提醒', 'Alerts only')) + tr(' · 重复失败、结果未变和操作循环', ' · Repeated failures, unchanged results and loops') +
    (policy.cap ? tr(' · 状态栏上下文上限 ', ' · Status line context limit ') + policy.cap + unit(policy.cap, ' tokens（含缓存，非累计）', ' token (includes cache, current context only)', ' tokens (includes cache, current context only)') : '')
}
function verify(p) {
  const { receipt, script, barrier, missingBase } = inspect(p,true)
  const undo = 'protect undo --' + p.scope + ' --confirm ' + code('undo', receipt)
  try {
    check(script && !missingBase, tr('脚本缺失', 'Script missing'))
    transaction(p.setup, digest(receipt.policy), () => {})
  } catch { throw new UserError(tr('运行文件不完整或正忙，请稍后重试。', 'Files are missing or busy. Try again shortly. ') + (barrier ?? tr('撤销命令为 ', 'To undo, run ') + undo)) }
  return tr('已核验本机配置与备份。', 'Local settings and backup verified. ') + summary(receipt.policy) + tr('。实际生效取决于 Claude Code。\n', '. Claude Code determines whether these settings take effect.\n') + (barrier ?? undo)
}
function apply(p, plan) {
  const { before, after, script, receipt } = plan
  mkdirSync(p.setup, { mode: 0o700 })
  const created = []
  let installed = false
  try {
    checkScope(p)
    for (const [path, bytes] of [[p.backup, before?.bytes ?? ''], [p.record, JSON.stringify({ receipt,
      checksum: digest(receipt) })], [p.script, script], [p.state, initial(receipt.policy)]]) {
      save(path, bytes)
      created.push(path)
    }
    if (!directory(p.config, false)) mkdirSync(p.config, { mode: 0o700 })
    replace(p, before, after)
    installed = true
    return verify(p)
  } catch (error) {
    if (!installed) {
      for (const path of created) unlinkSync(path)
      rmdirSync(p.setup)
    }
    throw error
  }
}
function validState(p,receipt) {
  try {
    const bytes=read(p.state,512*1024)?.bytes
    if (!bytes) return false
    const {data,checksum}=parse(bytes)
    return checksum===digest(data) && digest(data.policy)===digest(receipt.policy) &&
      Array.isArray(data.sessions) && Array.isArray(data.contexts) && /^[0-9a-f]{64}$/.test(data.key) &&
      bytes.equals(Buffer.from(JSON.stringify({data,checksum})))
  } catch { return false }
}
function undo(p, confirm) {
  const { receipt, backup, installed, script, barrier, record } = inspect(p,true)
  check(!barrier,barrier,'barrier')
  check(code('undo', receipt) === confirm, tr('撤销码不符，请先核验', 'The undo code didn’t match. Verify the settings first.'),'changed')
  const lock = join(p.setup, 'busy')
  save(lock, '')
  try {
    if (receipt.before === null) {
      unchanged(p, installed)
      unlinkSync(p.target)
      unchanged(p, null)
    } else {
      replace(p, installed, backup.bytes, receipt.mode)
      unchanged(p, { bytes: backup.bytes, mode: receipt.mode })
    }
    // Runtime state is not part of the settings proof. Its loss or corruption
    // must neither lock users into a hook nor delete unrecognized files.
    if (validState(p,receipt)) unlinkSync(p.state)
    for (const [path,verified] of [[p.script,script],[p.record,record],[p.backup,backup]]) {
      if (!verified) continue
      let current
      try { current=read(path,max) } catch { continue }
      if (current?.mode===verified.mode && current.bytes.equals(verified.bytes)) unlinkSync(path)
    }
  } finally { unlinkSync(lock) }
  if (!readdirSync(p.setup).length) {
    rmdirSync(p.setup)
    return null
  }
  // Keep links as links. Move only the directory entry within the same
  // private parent, outside the namespace used to detect an installation.
  const name='protect-retained-'+randomUUID()
  const destination=join(p.root,name)
  check(!stat(destination),tr('无法保留运行记录', 'Couldn’t save the activity log.'))
  renameSync(p.setup,destination)
  return name
}

function allowOnce(p, value) {
  const { receipt, script } = inspect(p)
  check(script && receipt.policy.block === true, tr('未接入自动拦截', 'Automatic blocking isn’t enabled.'),'invalidCode')
  transaction(p.setup, digest(receipt.policy), data => {
    try { allow(data, value) }
    catch { check(false, tr('放行码无效、已使用或已过期', 'This code is invalid, expired or already used.'), 'invalidCode') }
  })
}

function commit(p, options, expected, authorized) {
  check(options.block === authorized,tr('自动拦截须单独授权，请重新预览', 'Automatic blocking requires separate permission. Preview the change again.'),'invalid')
  check(code('apply',plan(p,options).receipt) === expected, tr('确认码不符或配置已变动，请重新预览', 'The code didn’t match or settings changed. Preview the change again.'),'changed')
  return withSettingsLock(() => {
    const verified = plan(p,options)
    check(code('apply',verified.receipt) === expected,tr('配置已变动，请重新预览', 'Settings changed. Preview the change again.'),'changed')
    return apply(p,verified)
  }, true)
}

// The app receives only validated scalars. Never forward a receipt, shell
// command, arbitrary property or error string across the process boundary.
function policyFields({policy}) {
  const {block,cap}=policy
  check(typeof block==='boolean' && Number.isSafeInteger(cap) && cap>=0 && cap<=999999999,
    tr('保护策略无效', 'Invalid protection rules.'),'damaged')
  return {block,cap}
}

function preview(action,receipt) {
  const quota=Boolean(receipt.parent), options=policyFields(receipt)
  return {state:'preview',plan:{action,confirm:code(action,receipt),existing:receipt.before!==null,
    quota,combined:quota && options.cap>0,...options}}
}

function status(p) {
  const {receipt,script,barrier}=inspect(p)
  if (!script) return {state:'damaged'}
  // A status check must not take a write lock or normalize the state file.
  if (!validState(p,receipt)) return {state:'damaged'}
  return {state:'connected',...policyFields(receipt),barrier:Boolean(barrier)}
}

export function protectionConfiguration(action,options,confirm,authorized) {
  const p=location('global')
  const root=directory(p.root)
  if (root && settingsBusy(p.root)) return {state:'busy'}
  const installed=root && directory(p.setup)
  if (installed && stat(join(p.setup,'busy'))) return {state:'busy'}
  if (action==='preview') return preview('apply',plan(p,options).receipt)
  if (action==='apply') {
    commit(p,options,confirm,authorized)
    return {state:'applied'}
  }
  if (!installed) return {state:action==='status'?'absent':'changed'}
  if (action==='status') return status(p)
  if (action==='preview-undo') {
    const {receipt,barrier}=inspect(p,true)
    return barrier ? {state:'barrier'} : preview('undo',receipt)
  }
  if (action==='undo') {
    const retained=withSettingsLock(()=>undo(p,confirm))
    return {state:retained?'retained':'restored'}
  }
  if (action==='allow-once') {
    allowOnce(p,confirm)
    return {state:'allowed'}
  }
  return {state:'invalid'}
}
