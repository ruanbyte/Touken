// This file is installed by itself. Only the approved language reaches the hook.
function tr(zh, en) {
  const {TOUKEN_LANGUAGE, LC_ALL, LC_MESSAGES, LANG} = process.env
  if (TOUKEN_LANGUAGE === 'zh-Hans' || TOUKEN_LANGUAGE === 'en') return TOUKEN_LANGUAGE === 'zh-Hans' ? zh : en
  return /^zh(?:[-_.@]|$)/i.test(LC_ALL || LC_MESSAGES || LANG || Intl.DateTimeFormat().resolvedOptions().locale) ? zh : en
}
// Installed as a standalone program. Only stdin and our private state are read.
import { closeSync, constants, fstatSync, fsyncSync, lstatSync, openSync, readFileSync,
  renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { createHash, createHmac, randomBytes } from 'node:crypto'
import { dirname, join } from 'node:path'

const minute = 60000
export const hash = data => createHash('sha256').update(data).digest('hex')
const digest = value => hash(JSON.stringify(value))
const random = n => randomBytes(n).toString('hex')
const encode = data => JSON.stringify({ data, checksum: digest(data) })
export const initial = policy => encode({ policy, key: random(32), sessions: [], contexts: [] })
const object = v => v !== null && typeof v === 'object' && !Array.isArray(v)
const id = v => typeof v === 'string' && v.length > 0 && v.length <= 512
const fresh = (at, now, minutes) => Number.isSafeInteger(at) && at <= now && now - at < minutes * minute
const safe = s => s.uid === process.getuid() && !(s.mode & 0o077)
const check = ok => { if (!ok) throw new Error(tr('保护记录无法核实，请检查配置', 'Can’t verify the protection history. Check your settings.')) }

// Concurrent callbacks must never consume the same exception twice. An
// abandoned lock or a broken file disables enforcement, never tool execution.
export function transaction(dir, expected, change) {
  for (const path of [dirname(dir), dir]) {
    const s = lstatSync(path)
    check(safe(s) && s.isDirectory())
  }
  const lock = join(dir, 'busy'), file = join(dir, 'state.json')
  for (let attempt = 0; ; attempt++) {
    try { closeSync(openSync(lock, 'wx', 0o600)); break }
    catch (e) {
      if (e.code !== 'EEXIST' || attempt >= 20) throw e
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5)
    }
  }
  try {
    const fd = openSync(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
    let bytes
    try {
      const s = fstatSync(fd)
      check(safe(s) && s.isFile() && s.nlink === 1 && s.size <= 512 * 1024)
      bytes = readFileSync(fd, 'utf8')
    } finally { closeSync(fd) }
    const { data, checksum } = JSON.parse(bytes)
    check(checksum === digest(data) && digest(data.policy) === expected)
    const result = change(data)
    const next = encode(data)
    if (next !== bytes) {
      const tmp = file + '.' + random(12)
      const out = openSync(tmp, 'wx', 0o600)
      try {
        try { writeFileSync(out, next); fsyncSync(out) } finally { closeSync(out) }
        renameSync(tmp, file)
      } catch (e) { unlinkSync(tmp); throw e }
    }
    return result
  } finally { unlinkSync(lock) }
}

// Compare completed calls only. A changed result is evidence of progress.
// A retry must match the next step in a repeated one-, two- or three-step cycle.
function risk(events, request) {
  for (const length of [1, 2, 3]) {
    const recent = events.slice(-3 * length)
    if (recent.length !== 3 * length || recent[0].request !== request) continue
    if (recent.every((e, i) => e.request === recent[i % length].request &&
        e.result === recent[i % length].result)) {
      if (length > 1) return tr('相同操作和结果已循环 3 轮', 'The same actions and results repeated three times')
      return recent[0].failed ? tr('相同操作连续失败 3 次，错误未变', 'The same action failed three times in a row with the same error') : tr('相同操作连续 3 次结果未变', 'The same action returned the same result three times in a row')
    }
  }
}

// https://code.claude.com/docs/en/statusline#context-window-fields
// Cache tokens are already included. A compacted window can have null or
// empty current_usage. Never carry the pre-compaction limit across that gap.
function contextCount(window) {
  if (!object(window)) return
  const { total_input_tokens: input, total_output_tokens: output, current_usage: usage } = window
  const count = n => Number.isSafeInteger(n) && n >= 0
  if (![input, output, input + output].every(count)) return
  if (usage !== undefined) {
    if (!object(usage) || !(input || output)) return
    const parts = [usage.input_tokens, usage.cache_creation_input_tokens, usage.cache_read_input_tokens]
    if (!parts.every(count) || parts.reduce((a,b) => a+b) !== input || usage.output_tokens !== output) return
  }
  return input + output
}

function active(data, pending, now) {
  return fresh(pending.at, now, 5) && (!pending.limit || data.contexts.some(x =>
    x.session === pending.limit && fresh(x.at, now, 2) && x.count >= data.policy.cap))
}

// Permission/Vim toggles can replay the last API response. An identical
// input/output pair cannot prove a new response, so keep its original time.
function observe(data, session, window, tag, now) {
  const count = session ? contextCount(window) : undefined
  const prior = data.contexts.find(x => x.session === session)
  data.contexts = session ? data.contexts.filter(x => x.session !== session) : []
  let current
  if (count !== undefined) {
    const sample = tag('usage', window.total_input_tokens, window.total_output_tokens)
    const at = prior?.sample === sample ? prior.at : now
    if (fresh(at, now, 2)) current = count
    data.contexts = [...data.contexts.slice(-63), { session, sample, at, seen: now, count: current }]
  }
  // A cap and a repeated call are independent reasons to stop. Invalidate
  // grants on transitions, even if no tool fired during the gap.
  const capped = current >= data.policy.cap ? tag(session, null) : null
  for (const row of data.sessions) {
    if (!row.pending) continue
    if (row.pending.limit ? !active(data, row.pending, now) : row.key === capped) delete row.pending
  }
  if (current !== undefined) return tr('上下文 ', 'Context ') + current + ' / ' + data.policy.cap + tr(' tokens', data.policy.cap===1 ? ' token':' tokens')
}

function decide(data, event, source) {
  const now = Date.now(), { policy } = data
  if (policy.scope === 'project') {
    const base = process.env.CLAUDE_PROJECT_DIR || process.cwd()
    if (hash(join(base, '.claude', 'settings.local.json')) !== policy.target) return
  }
  const tag = (...values) => createHmac('sha256', data.key).update(JSON.stringify(values)).digest('hex')
  const session = object(event) && id(event.session_id) ? tag('session', event.session_id) : null
  data.contexts = data.contexts.filter(x => fresh(x.seen ?? x.at, now, 10))
  for (const context of data.contexts) {
    if (!fresh(context.at, now, 2)) delete context.count
  }
  data.sessions = data.sessions.filter(x => fresh(x.at, now, 10))
  for (const row of data.sessions) {
    if (row.pending && !active(data, row.pending, now)) delete row.pending
  }
  if (source === 'context' && policy.cap) return observe(data, session, event?.context_window, tag, now)
  if (!session) {
    // A missing or oversized result breaks the chain. We cannot attribute
    // this gap to a particular session, so do not infer consecutive calls.
    if (source === 'PostToolUse' || source === 'PostToolUseFailure') data.sessions = []
    return
  }
  const { hook_event_name: kind, tool_name, tool_input, tool_use_id, prompt_id, agent_id, cwd } = event
  if (kind !== source || (agent_id != null && !id(agent_id))) return
  const key = tag(session, agent_id), turn = tag('turn', prompt_id)
  const row = data.sessions.find(x => x.key === key) ?? { key }
  if (!id(tool_name) || !object(tool_input) || !id(tool_use_id) ||
      (prompt_id != null && !id(prompt_id)) || (cwd != null && typeof cwd !== 'string')) {
    delete row.pending
    if (kind !== 'PreToolUse') row.events = []
    return
  }
  const request = tag('request', cwd, tool_name, tool_input)
  if (row.turn !== turn) {
    Object.assign(row, { turn, events: [] })
    // A denial can end the turn. Only an explicit grant on the same,
    // still-active context limit may carry to the next prompt.
    if (!row.pending?.limit || !row.pending.allowed) delete row.pending
  }
  row.at = now
  data.sessions = [...data.sessions.filter(x => x !== row).slice(-63), row]
  if (kind === 'PostToolUse' || kind === 'PostToolUseFailure') {
    const failed = kind === 'PostToolUseFailure'
    const call = tag('call', tool_use_id)
    if (row.events.some(e => e.call === call)) return
    delete row.pending
    if (event.is_interrupt || (failed ? typeof event.error !== 'string' || !event.error :
        event.tool_response == null || event.tool_response.interrupted === true)) {
      row.events = []
      return
    }
    const result = failed ? tag('error', event.error) : tag('result', event.tool_response)
    row.events = [...row.events.slice(-8), { call, request, result, failed }]
    return
  }
  if (kind !== 'PreToolUse') return
  const context = !agent_id && data.contexts.find(x => x.session === session)
  const limit = context && policy.cap && context.count >= policy.cap ? session : null
  const reason = limit ?
    tr('上下文已达 ', 'Context reached the ') + policy.cap + tr(' tokens 上限', '-token limit') : risk(row.events, request)
  const pending = row.pending
  if (pending && (pending.limit !== limit || pending.request !== request || !reason)) delete row.pending
  if (!reason) return
  const message = 'Touken · ' + reason
  if (!policy.block) return { systemMessage: message + tr('。仅提醒，工具照常检查权限。', '. Alert only. Normal permission checks still apply.') }
  if (row.pending?.allowed === true) {
    delete row.pending
    // Never return "allow": that would bypass Claude's own permission checks.
    return { systemMessage: tr('Touken · 本次解除拦截，仍需通过原有权限检查。', 'Touken · This block is lifted for one retry. Normal permission checks still apply.') }
  }
  row.pending ??= { request, limit, code: random(12), at: now, allowed: false }
  // stopReason remains in the conversation. Keep the code out of it.
  return { continue: false, stopReason: message + tr('。如需重试，请查看拦截提示中的放行码。', '. To retry, use the one-time code in the block notification.'),
    systemMessage: message + tr('。已拦截，放行码从首次拦截起最多 5 分钟有效。', '. Action blocked. The code expires five minutes after the first block. ') +
      (policy.scope === 'global' ? tr('可在 Touken 中输入下方放行码。', 'Enter the code below in Touken. ') : '') +
      tr('命令行参数为 protect allow-once --', policy.scope === 'global' ? 'Or run protect allow-once --' : 'Run protect allow-once --') +
      policy.scope + ' --code ' + row.pending.code,
    hookSpecificOutput: { hookEventName: kind, permissionDecision: 'deny', permissionDecisionReason: message } }
}

export function allow(data, code) {
  const row = data.sessions.find(x => x.pending?.code === code)
  if (!row || row.pending.allowed !== false || !active(data, row.pending, Date.now()))
    throw new Error(tr('放行码无效、已使用或已过期', 'This code is invalid, expired or already used.'))
  row.pending.allowed = true
}

async function run() {
  const chunks = []
  let size = 0
  for await (const chunk of process.stdin) {
    size += chunk.length
    if (size <= 1024 * 1024) chunks.push(chunk)
  }
  let event
  if (size <= 1024 * 1024) {
    try { event = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks))) }
    catch { /* A failed statusLine observation invalidates previous readings. */ }
  }
  const [source, expected] = process.argv.slice(2)
  const answer = transaction(import.meta.dirname, expected, data => decide(data, event, source))
  if (answer) console.log(typeof answer === 'string' ? answer : JSON.stringify(answer))
}

if (import.meta.main) {
  try { await run() }
  catch { /* Fail open. Claude may record stderr, so never echo input or errors. */ }
}
