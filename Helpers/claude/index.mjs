#!/usr/bin/env node
import { t as tr, formatLocale, UserError, commandArguments, language } from '../language.mjs'
import { closeSync, fchmodSync, fsyncSync, linkSync, mkdirSync, openSync, readFileSync, renameSync,
  rmdirSync, unlinkSync, writeFileSync } from 'node:fs'
import { createHash, randomUUID } from 'node:crypto'
import { join } from 'node:path'
import { acquireSettings, settingsBusy } from './lock.mjs'
import { cacheData, directory, display, paths, project, read, readQuota, stat } from './collector.mjs'

export { readQuota }


const max = 1024 * 1024
const hash = bytes => createHash('sha256').update(bytes).digest('hex')
const fail = (message,state) => { throw Object.assign(new UserError(message),{state}) }
const requireValue = (ok, message,state) => { if (!ok) fail(message,state) }
const code = (action, p, receipt) => hash(JSON.stringify([action, p.settings, receipt]))
const quoted = value => {
  requireValue(!/[\p{Cc}\p{Cf}]/u.test(value), tr('路径含控制字符，停止配置', 'This path contains control characters. Setup stopped.'))
  return "'" + value.replaceAll("'", "'\\''") + "'"
}
// A bare "claude ..." would invoke a different program if pasted into a shell.
const invocation = args => [quoted(process.execPath), quoted(process.argv[1]),
  ...(/^--language(?:=|$)/.test(process.argv[2]) ? ['--language', language()] : []),
  ...(import.meta.main ? [] : ['claude']), args].join(' ')

function parse(bytes) {
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)) }
  catch { fail(tr('文件不是有效的 UTF-8 JSON，请先检查原文件', 'Check the original file. It must contain valid UTF-8 JSON.'),'invalidSettings') }
}
function settings(p) {
  if (!directory(p.config, false)) return null
  return read(p.settings, max, false)
}
// Locate only the direct members of an already validated JSON object. Splice
// additions at container boundaries to preserve unrelated bytes and numbers.
export function members(text, start) {
  const result = new Map()
  const token = /"(?:[^"\\]|\\.)*"(?:(\s*:)\s*)?|[{}\[\]]/g
  token.lastIndex = start + 1
  let depth = 1, match
  while ((match = token.exec(text))) {
    const c = match[0][0]
    if (c === '{' || c === '[') depth++
    if ((c === '}' || c === ']') && --depth === 0) break
    if (depth === 1 && match[1]) {
      const key = JSON.parse(match[0].slice(0, match[0].lastIndexOf(':')))
      requireValue(!result.has(key), tr('设置含重复字段，请先检查原文件', 'The settings file contains duplicate keys. Check the original file.'),'invalidSettings')
      result.set(key, token.lastIndex)
    }
  }
  return result
}

// Both installers change the same file. Serialize mutations, and bind the
// second confirmation to the first installer's verified receipt as well as
// the complete settings bytes. No lock is needed for a read-only preview.
export function withSettingsLock(change, create = false) {
  const p = paths()
  if (create) privateDirectory(p.root)
  else requireValue(directory(p.root), tr('尚未接入', 'Not connected'))
  const release = acquireSettings(p.root)
  if (!release) fail(tr('设置文件正被使用或上次操作未完成，请检查 ~/.token-preview/claude-settings.busy', 'Settings are in use or a previous change was interrupted. Check ~/.token-preview/claude-settings.busy.'),'busy')
  try { return change() } finally { release() }
}

function installedLayer(p, kind) {
  const guard = kind === 'protect'
  const dir = guard ? p.globalProtection : p.setup
  if (!directory(dir)) return null
  const file = read(join(dir,'receipt.json'),2048)
  requireValue(file,tr('接入记录缺失，已停止', 'The connection record is missing. Setup stopped.'))
  const record = parse(file.bytes)
  const receipt = guard ? record?.receipt : record
  const identity = receipt && hash(JSON.stringify(receipt))
  if (guard) requireValue(receipt?.policy?.version === 1 && identity === record.checksum &&
    receipt.policy.scope === 'global' && receipt.policy.target === hash(p.settings),tr('全局保护接入记录无法核实', 'Couldn’t verify the global protection settings.'))
  else requireValue(receipt?.version === 1,tr('额度接入记录无法核实', 'Couldn’t verify the status line connection.'))
  const backup = read(join(dir,'settings.backup'),max)
  requireValue(backup && (receipt.before === null ? backup.bytes.length === 0 && receipt.mode === null :
    hash(backup.bytes) === receipt.before && Number.isInteger(receipt.mode) &&
    receipt.mode >= 0 && receipt.mode <= 0o777 && !(receipt.mode & 0o022)), tr('原设置备份无法核实，已停止', 'Couldn’t verify the original settings backup. No changes made.'))
  const script = read(join(dir, guard ? 'runner.mjs' : 'collector.mjs'),max)
  requireValue(!script || hash(script.bytes) === (guard ? receipt.policy.script : receipt.script),
    tr('接入脚本已变动，已停止覆盖', 'The installed script has changed. It was left untouched.'))
  return { receipt, backup, script, identity, kind, record:file }
}

export function inspectGlobal(kind, recovery=false) {
  const p = paths()
  requireValue(directory(p.root), tr('尚未接入', 'Not connected'))
  const own = installedLayer(p,kind)
  requireValue(own, tr('尚未接入', 'Not connected'))
  const peer = installedLayer(p,kind === 'protect' ? 'quota' : 'protect')
  const [base,top] = peer && own.receipt.parent ? [peer,own] : [own,peer]
  // A missing lower script makes the combined installation unusable, but
  // cannot invalidate the verified chain of backups. Never relax the check
  // for an edited script, settings file, receipt, permissions or backup.
  const missingBase=Boolean(top && !base.script)
  requireValue(base.receipt.parent === undefined && (!top ||
    top.receipt.parent === base.identity && top.receipt.before === base.receipt.after &&
    top.receipt.mode === 0o600), tr('组合设置的接入顺序、备份或脚本无法核实，请保留所有备份。', 'Couldn’t verify the order of changes, backups or scripts. Keep all backups.'))
  requireValue(recovery || !missingBase,tr('底层接入脚本已缺失，请按相反顺序撤销两项接入。', 'An earlier script is missing. Undo both connections in reverse order.'),'damaged')
  const current = settings(p)
  requireValue(current?.mode === 0o600 && hash(current.bytes) === (top ?? base).receipt.after,
    tr('用户设置或权限已变动，已停止覆盖。请核对 ~/.token-preview 中的原设置备份与当前文件。', 'Your settings or permissions have changed. Compare the backup in ~/.token-preview with the current file before making changes.'),'conflict')
  const barrier = top && own === base ? (kind === 'quota' ?
    tr('请先撤销后接入的全局保护，运行 protect verify --global 获取撤销码。', 'Remove global protection first. Run protect verify --global for an undo code.') :
    tr('请先撤销后接入的额度状态栏，运行 claude verify 获取撤销码。', 'Disconnect the status line first. Run claude verify for an undo code.')) : null
  return { ...own, barrier, current, installed:current, missingBase }
}

export function installedPeer(kind, before) {
  const p = paths()
  const quota = kind === 'protect'
  if (!directory(p.root) || !directory(quota ? p.setup : p.globalProtection)) return null
  const peer = inspectGlobal(quota ? 'quota' : 'protect')
  requireValue(peer.script && before?.bytes.equals(peer.current.bytes) && before.mode === peer.current.mode,
    tr('已有接入无法核验，请先检查原有配置和脚本', 'Couldn’t verify the existing connection. Check the settings and scripts.'))
  return peer
}

// Do not let a project's NODE_OPTIONS inject a preload into a session-data reader.
const legacyCommand = p => quoted(process.execPath) + ' ' + quoted(p.script)
const collectorCommand = (p, locale=language()) => '/usr/bin/env -i HOME=' + quoted(p.home) +
  ' PATH=/usr/bin:/bin ' + (locale ? 'TOUKEN_LANGUAGE=' + locale + ' ' : '') + legacyCommand(p)
const status = command => ({ type:'command', command })

// A single official statusLine can carry both projections. Replace only our
// previously verified command, never an arbitrary user-supplied command.
export function sharedStatus(before, policy, peer) {
  const p = paths()
  const key = hash(JSON.stringify(policy))
  const runner = join(p.globalProtection, 'runner.mjs')
  const prior = [process.execPath, runner, 'context', key].map(quoted).join(' ')
  if (peer.kind === 'quota') requireValue(peer.script.bytes.equals(readFileSync(new URL('./collector.mjs',import.meta.url))),
    tr('请先核对并重新接入新版额度状态栏，再添加上下文上限。', 'Reconnect the latest status line before adding a context limit.'))
  const raw = before.bytes.toString('utf8')
  const start = members(raw,raw.indexOf('{')).get('statusLine')
  // Accept an exact command from either language or a verified earlier installation.
  const candidates = peer.kind === 'quota' ? [legacyCommand(p)] : [prior]
  for (const locale of ['', 'en', 'zh-Hans']) {
    const prefix = '/usr/bin/env -i PATH=/usr/bin:/bin ' + (locale ? 'TOUKEN_LANGUAGE=' + locale + ' ' : '')
    candidates.push(peer.kind === 'quota' ? collectorCommand(p, locale) : prefix + prior)
  }
  const original = candidates.map(c => JSON.stringify(status(c))).find(s => start != null && raw.startsWith(s,start))
  requireValue(original, tr('原状态栏命令无法核实，已保留原设置', 'Couldn’t verify the existing status line command. Your settings are unchanged.'))
  const command = collectorCommand(p) + ' ' + key + ' ' + policy.script
  const bytes = Buffer.from(raw.slice(0,start) + JSON.stringify(status(command)) + raw.slice(start+original.length))
  return {bytes,command}
}
function plan(p) {
  if (directory(p.root)) {
    requireValue(!stat(p.setup), tr('已有接入记录，请先运行 ', 'Already connected. Run ') + invocation('verify'))
    cacheData(p)
  }
  const before = settings(p)
  const config = before ? parse(before.bytes) : {}
  requireValue(config && typeof config === 'object' && !Array.isArray(config), tr('配置须为 JSON 对象', 'Settings must be a JSON object.'),'invalidSettings')
  const peer = installedPeer('quota',before)
  const combined = peer?.receipt.policy.cap ? sharedStatus(before,peer.receipt.policy,peer) : null
  requireValue(combined || !Object.hasOwn(config, 'statusLine'), tr('已有 statusLine，已保留原配置。暂不支持串联其他命令。', 'Your existing statusLine is unchanged. Combining it with another command isn’t supported.'),'custom')
  requireValue(!config.disableAllHooks && !config.allowManagedHooksOnly, tr('当前设置不允许用户状态栏，已停止配置', 'These settings prevent a custom status line. Setup stopped.'),'restricted')
  const script = readFileSync(new URL('./collector.mjs', import.meta.url))
  const command = combined?.command ?? collectorCommand(p)
  const addition = '"statusLine": ' + JSON.stringify(status(command))
  // Splice exactly one property. Never reserialize other settings, including
  // long integers, escaped characters, indentation, CRLF or trailing whitespace.
  const original = before ? before.bytes.toString('utf8') : '{\n}\n'
  const start = original.indexOf('{') + 1
  members(original,start-1)
  const newline = original.includes('\r\n') ? '\r\n' : '\n'
  const after = combined?.bytes ?? Buffer.from(original.slice(0, start) + newline + '  ' + addition +
    (Object.keys(config).length ? ',' : '') + original.slice(start))
  requireValue(after.length <= max && parse(after).statusLine.command === command, tr('变更后设置文件无效或过大', 'The updated settings would be invalid or too large.'))
  const receipt = { version: 1, before: before ? hash(before.bytes) : null, mode: before?.mode ?? null,
    after: hash(after), script: hash(script), parent:peer?.identity }
  return { before, after, script, receipt, addition, combined }
}

function checkCurrent(p, expected) {
  const current = settings(p)
  requireValue(expected ? current?.bytes.equals(expected.bytes) && current.mode === expected.mode : !current,
    tr('用户设置已变动，已停止覆盖。请重新核对设置和备份。', 'Your settings changed. Check the current file and its backup before trying again.'),'changed')
}
function replace(p, expected, bytes, mode = 0o600) {
  const tmp = p.settings + '.' + randomUUID()
  const fd = openSync(tmp, 'wx', 0o600)
  try {
    try {
      writeFileSync(fd, bytes)
      fchmodSync(fd, mode)
      fsyncSync(fd)
    } finally { closeSync(fd) }
    checkCurrent(p, expected)
    if (expected) renameSync(tmp, p.settings)
    else linkSync(tmp, p.settings) // The destination must still be absent.
  } finally { if (stat(tmp)) unlinkSync(tmp) }
}

function clearCache(p) {
  if (cacheData(p)) unlinkSync(p.usage)
}
const inspect = (recovery=false) => inspectGlobal('quota',recovery)

// This entrypoint is side-effect free, including when a script, backup,
// credential scope or status cache has been removed or replaced.
export function readAuthorizedQuota() {
  try {
    const p = paths()
    if ((process.env.CLAUDE_CONFIG_DIR && process.env.CLAUDE_CONFIG_DIR !== p.config) ||
        !directory(p.root) || settingsBusy(p.root) || !inspect().script || !cacheData(p)) return null
    return readQuota()
  } catch { return null }
}

function verify(p) {
  const { receipt, script, barrier, missingBase } = inspect(true)
  const undo = invocation('undo --confirm ' + code('undo', p, receipt))
  let cache
  const recovery = barrier ?? tr('恢复原设置请运行 ', 'Restore your settings with ') + undo
  try { cache = cacheData(p) }
  catch { fail(tr('无法核实额度缓存，将保留该文件。', 'Couldn’t verify the cached limits. The cache was kept. ') + recovery) }
  requireValue(script && cache && !missingBase, tr('接入文件缺失。', 'Some connection files are missing. ') + recovery)
  return tr('用户设置、采集脚本和备份核对通过。', 'User settings, collector and backup verified. ') +
    (display(readQuota()) ? tr('已收到有效额度。', 'Usage limits received.') : tr('尚无有效额度。请在已信任的 Claude Code 会话中等待官方回传。', 'No current limits. Wait for an update from a trusted Claude Code session.')) +
    '\n' + (barrier ?? tr('如需恢复原设置，运行 ', 'To restore your settings, run ') + undo)
}

function privateDirectory(path, privateOnly = true) {
  if (!directory(path, privateOnly)) mkdirSync(path, { mode: 0o700 })
}
function apply(p, confirm) {
  requireValue(confirm === code('apply', p, plan(p).receipt), tr('确认码不符或设置已变动，请重新运行 ', 'The code didn’t match or your settings changed. Run ') + invocation('preview'),'changed')
  return withSettingsLock(() => applyLocked(p,confirm), true)
}
function applyLocked(p, confirm) {
  const { before, after, script, receipt } = plan(p)
  requireValue(confirm === code('apply', p, receipt), tr('确认码不符或设置已变动，请重新运行 ', 'The code didn’t match or your settings changed. Run ') + invocation('preview'),'changed')
  mkdirSync(p.setup, { mode: 0o700 }) // Exclusive claim. Never reuse an earlier backup.
  const created = []
  function save(file, bytes) {
    const fd = openSync(file, 'wx', 0o600)
    created.push(file)
    try { writeFileSync(fd, bytes); fsyncSync(fd) } finally { closeSync(fd) }
  }
  let changed = false
  try {
    checkCurrent(p, before)
    save(p.backup, before?.bytes ?? Buffer.alloc(0))
    save(p.receipt, JSON.stringify(receipt))
    save(p.script, script)
    privateDirectory(p.cache)
    clearCache(p)
    save(p.usage, JSON.stringify(project(null, 0)))
    privateDirectory(p.config, false)
    replace(p, before, after)
    changed = true
    return verify(p)
  } catch (error) {
    // Keep the recovery copy if another writer intervened after the rename.
    if (!changed) {
      for (const file of created.reverse()) unlinkSync(file)
      rmdirSync(p.setup)
    }
    throw error
  }
}

function undo(p, confirm) {
  const { receipt, backup, current, script, barrier } = inspect(true)
  requireValue(!barrier,barrier,'barrier')
  requireValue(confirm === code('undo', p, receipt), tr('撤销码不符，请先运行 ', 'The undo code didn’t match. Run ') + invocation('verify'),'changed')
  // A damaged or foreign cache must never prevent removal of an authorized
  // statusLine. Restore only after validating the original settings and script.
  if (receipt.before === null) {
    checkCurrent(p, current)
    unlinkSync(p.settings)
    checkCurrent(p, null)
  } else {
    replace(p, current, backup.bytes, receipt.mode)
    checkCurrent(p, { bytes: backup.bytes, mode: receipt.mode })
  }
  if (script) unlinkSync(p.script)
  let cacheRetained = false
  try { clearCache(p) } catch { cacheRetained = true }
  unlinkSync(p.receipt)
  unlinkSync(p.backup)
  rmdirSync(p.setup)
  return cacheRetained
}

// App previews are read-only, even with a broken installation. Never send
// settings, private paths, shell snippets or raw error messages to the UI.
export function quotaConfiguration(action,confirm) {
  const p = paths()
  if (process.env.CLAUDE_CONFIG_DIR && process.env.CLAUDE_CONFIG_DIR !== p.config)
    return {state:'configDir'}
  const root = directory(p.root)
  if (root && settingsBusy(p.root)) return {state:'busy'}
  const installed = root && directory(p.setup)
  if (action === 'status') {
    if (!installed) return {state:'absent'}
    const {script} = inspect()
    const sample = script && readAuthorizedQuota()
    return sample ? {state:'connected',sample} : {state:'damaged'}
  }
  if (action === 'preview') {
    const {receipt,barrier,combined} = installed ? inspect(true) : plan(p)
    if (barrier) return {state:'barrier'}
    const operation = installed ? 'undo' : 'apply'
    return {state:'preview',plan:{action:operation,confirm:code(operation,p,receipt),
      existing:receipt.before !== null,protection:Boolean(receipt.parent),combined:Boolean(combined)}}
  }
  if (!/^[a-f0-9]{64}$/.test(confirm ?? '')) return {state:'invalid'}
  if (action === 'apply' && !installed) {
    apply(p,confirm)
    return {state:'applied'}
  }
  if (action === 'undo' && installed)
    return {state:withSettingsLock(() => undo(p,confirm)) ? 'retained' : 'restored'}
  return {state:'changed'}
}
