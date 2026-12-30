// This file is installed by itself. Only the approved language reaches the hook.
function tr(zh, en) {
  const {TOUKEN_LANGUAGE, LC_ALL, LC_MESSAGES, LANG} = process.env
  if (TOUKEN_LANGUAGE === 'zh-Hans' || TOUKEN_LANGUAGE === 'en') return TOUKEN_LANGUAGE === 'zh-Hans' ? zh : en
  return /^zh(?:[-_.@]|$)/i.test(LC_ALL || LC_MESSAGES || LANG || Intl.DateTimeFormat().resolvedOptions().locale) ? zh : en
}
// Standalone statusLine program. No CLI dependencies, shell, credentials or network.
// https://code.claude.com/docs/en/statusline#available-data
import { closeSync, constants, fstatSync, lstatSync, openSync, readFileSync,
  renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { createHash, randomUUID } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { homedir } from 'node:os'
import { isAbsolute, join } from 'node:path'
import { isDeepStrictEqual } from 'node:util'

const schema = 'token-preview/claude-statusline/v1'
const windows = { five_hour: 5 * 3600, seven_day: 7 * 86400 }
const seconds = () => Math.floor(Date.now() / 1000)
const empty = () => ({ schema, observedAt: 0, rate_limits: {} })
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const measured = value => object(value) && !['estimated','isEstimated','is_estimated','isEstimate']
  .some(key => key in value && value[key] !== false) &&
  (typeof value.source !== 'string' || !/^estimat/i.test(value.source))

export function project(payload, observedAt, now = observedAt) {
  if (!measured(payload) || !measured(payload.rate_limits) ||
      !Number.isSafeInteger(observedAt) || observedAt <= 0 || observedAt > now || now >= observedAt + 300)
    return empty()
  const rate_limits = {}
  for (const [key, span] of Object.entries(windows)) {
    const row = payload.rate_limits[key]
    if (!measured(row)) continue
    const { used_percentage, resets_at } = row
    if (Number.isFinite(used_percentage) && used_percentage >= 0 && used_percentage <= 100 &&
        Number.isSafeInteger(resets_at) && resets_at > now && resets_at <= observedAt + span)
      rate_limits[key] = { used_percentage, resets_at }
  }
  return { schema, observedAt, rate_limits }
}

export function paths() {
  const home = homedir()
  if (!isAbsolute(home) || !process.getuid) throw new Error(tr('需要 macOS 用户目录', 'A macOS home directory is required.'))
  const root = join(home, '.token-preview'), cache = join(root, 'claude')
  const setup = join(root, 'claude-setup'), config = join(home, '.claude')
  return { home, root, cache, setup, config, globalProtection: join(root, 'protect-global'),
    usage: join(cache, 'usage.json'),
    script: join(setup, 'collector.mjs'), backup: join(setup, 'settings.backup'),
    receipt: join(setup, 'receipt.json'), settings: join(config, 'settings.json') }
}

export const stat = file => lstatSync(file, { throwIfNoEntry: false })

function owned(s, isDirectory, privateOnly) {
  if (s.uid !== process.getuid() || (s.mode & (privateOnly ? 0o077 : 0o022)) ||
      (isDirectory ? !s.isDirectory() : !s.isFile() || s.nlink !== 1))
    throw new Error(tr('请检查配置文件和目录的归属、权限或链接', 'Check file ownership, permissions and links for the settings folder.'))
}
export function directory(path, privateOnly = true) {
  const entry = stat(path)
  if (entry) owned(entry, true, privateOnly)
  return Boolean(entry)
}
export function read(file, max, privateOnly = true) {
  const entry = stat(file)
  if (!entry) return null
  owned(entry, false, privateOnly)
  const fd = openSync(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const s = fstatSync(fd)
    owned(s, false, privateOnly)
    if (s.size > max) throw new Error(tr('文件过大，已停止读取', 'This file is too large to read.'))
    const bytes = readFileSync(fd)
    if (bytes.length !== s.size) throw new Error(tr('文件已变动，请重新检查', 'The file changed while it was open. Check it again.'))
    return { bytes, mode: s.mode & 0o777 }
  } finally { closeSync(fd) }
}

// Only a confirmed setup creates the cache. A late Claude process cannot
// recreate it after undo. Reject foreign files rather than overwriting them.
export function cacheData(p) {
  if (!directory(p.root) || !directory(p.cache)) return null
  const file = read(p.usage, 2048)
  if (!file) return null
  const data = JSON.parse(file.bytes)
  // Validate at observation time so an expired but well-formed reading can
  // still be replaced. A schema string alone doesn't identify our files.
  if (data?.schema !== schema || !isDeepStrictEqual(data, project(data, data.observedAt)))
    throw new Error(tr('额度缓存格式不符', 'The cached usage limits are in an unsupported format.'))
  return data
}
export function readQuota(now = seconds()) {
  let result = empty()
  try {
    const p = paths()
    const data = directory(p.root) && directory(p.setup) && stat(p.script)?.isFile() && cacheData(p)
    if (data) result = project(data, data.observedAt, now)
  } catch { /* Missing or unsafe data is unavailable. Never echo rejected input. */ }
  return { ...result, verified: false, detailOnly: true }
}

export function display({ rate_limits }) {
  return Object.keys(windows).filter(k => rate_limits[k]).map(k =>
    (k === 'five_hour' ? '5h ' : '7d ') + rate_limits[k].used_percentage + '%').join(' · ')
}

async function input() {
  const chunks = []
  let size = 0
  try {
    for await (const chunk of process.stdin) {
      size += chunk.length
      if (size <= 1024 * 1024) chunks.push(chunk)
    }
    if (size <= 1024 * 1024) return JSON.parse(Buffer.concat(chunks))
  } catch { /* Malformed input also invalidates the previous reading. */ }
}

// The optional second consumer is the verified, local global protection
// runner only. Never execute an arbitrary statusLine or forward the raw payload.
function context(p, payload) {
  const [key, expected] = process.argv.slice(2)
  if (![key,expected].every(s => typeof s === 'string' && /^[a-f0-9]{64}$/.test(s))) return
  if (!directory(p.globalProtection)) return
  const path = join(p.globalProtection,'runner.mjs')
  const runner = read(path,1024 * 1024)
  if (!runner || createHash('sha256').update(runner.bytes).digest('hex') !== expected) return
  const window = payload?.context_window ?? {}
  let { total_input_tokens, total_output_tokens } = window
  // After /compact a null or empty breakdown supersedes stale totals. Project
  // invalid totals as missing even for an older runner that ignores current_usage.
  if (Object.hasOwn(window,'current_usage')) {
    const usage = window.current_usage
    const parts = ['input_tokens','cache_creation_input_tokens','cache_read_input_tokens'].map(k=>usage?.[k])
    if (!parts.every(n=>Number.isSafeInteger(n) && n>=0) ||
        parts[0]+parts[1]+parts[2] !== total_input_tokens ||
        usage?.output_tokens !== total_output_tokens || !(total_input_tokens || total_output_tokens)) {
      total_input_tokens = total_output_tokens = null
    }
  }
  const projected = { session_id:typeof payload?.session_id === 'string' && payload.session_id.length <= 512 ?
    payload.session_id : null, context_window: {
    total_input_tokens:Number.isSafeInteger(total_input_tokens) ? total_input_tokens : null,
    total_output_tokens:Number.isSafeInteger(total_output_tokens) ? total_output_tokens : null
  } }
  const result = spawnSync(process.execPath,[path,'context',key],{
    input:JSON.stringify(projected),env:{TOUKEN_LANGUAGE:tr('zh-Hans', 'en')},encoding:'utf8',maxBuffer:1024,timeout:1000
  })
  // The independently installed runner may still use the old Chinese
  // "Token" label. Only forward a complete, recognized numeric status line.
  const line = /^(?:上下文 \d+ \/ \d+ (?:Token|tokens)|Context \d+ \/ (?:1 token|\d+ tokens))\n$/
  if (result.status === 0 && line.test(result.stdout)) return result.stdout.trim()
}

function collect(p, payload) {
  const prior = cacheData(p)
  if (!prior) return
  const now = seconds()
  let current = project(payload, now)
  // Vim mode and permission toggles can replay an unchanged observation.
  // Never extend freshness solely because an old window was repeated or removed.
  const keys = Object.keys(current.rate_limits)
  if (keys.length && keys.every(k => {
    const a = prior.rate_limits?.[k], b = current.rate_limits[k]
    return a?.used_percentage === b.used_percentage && a.resets_at === b.resets_at
  })) current.observedAt = prior.observedAt
  if (!Number.isSafeInteger(current.observedAt) || current.observedAt > now) current = empty()
  const bytes = JSON.stringify(current)
  if (JSON.stringify(prior) !== bytes) {
    const tmp = p.usage + '.' + randomUUID()
    const fd = openSync(tmp, 'wx', 0o600)
    try {
      try { writeFileSync(fd, bytes) } finally { closeSync(fd) }
      if (!cacheData(p) || !stat(p.script)) return
      renameSync(tmp, p.usage)
    } finally { if (stat(tmp)) unlinkSync(tmp) }
  }
  const line = display(project(current, current.observedAt, now))
  if (line) return tr('Claude 已用 ', 'Claude usage ') + line
}

if (import.meta.main) {
  try {
    const p = paths()
    if (directory(p.root) && directory(p.setup) && stat(p.script)) {
      const payload = await input()
      const lines = []
      // Losing a quota window must not retain an obsolete context limit,
      // and an unavailable runner must not suppress the official readings.
      for (const projectLine of [collect,context]) {
        try { lines.push(projectLine(p,payload)) } catch { /* Independent consumers. */ }
      }
      const line = lines.filter(Boolean).join(' · ')
      if (line) console.log(line)
    }
  }
  catch { /* Claude may log stderr. Never include payloads, paths or errors. */ }
}
