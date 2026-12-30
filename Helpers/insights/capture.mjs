// Only the current turn's transient tool state ever holds inputs for equality
// checks. The ledger holds opaque event keys, counts and fixed enums only.
import {operationLimit,timingLimit} from './index.mjs'
import {digest} from '../readers/core.mjs'

const categories = [
  ['fix', /修复|修正|排错|排查|解决故障|\b(?:fix|debug|troubleshoot|repair)\b/i],
  ['review', /审查|评审|审计|审阅|\b(?:review|audit)\b/i],
  ['refactor', /重构|整理代码|\brefactor\b/i],
  ['test', /测试|回归|验收|\b(?:tests?|verify|validate)\b/i],
  ['docs', /文档|说明书|写说明|教程|\b(?:document|documentation|docs|readme|tutorial)\b/i],
  ['research', /调研|调查|分析|研究|解释|比较|了解|\b(?:research|investigate|analyze|compare|explain)\b/i],
  ['feature', /开发|实现|增加|新增|添加|构建|创建|\b(?:implement|build|create|add|develop)\b/i],
]
const token = s => typeof s === 'string' && s.length <= 512 && !!s.trim()
function category(text) {
  if (typeof text !== 'string' || !text.trim()) return null
  const head = text.slice(0,4096).trimStart()
  if (/^(?:# AGENTS\.md instructions|<environment_context>|<permissions instructions>|<system-reminder>|<local-command-)/.test(head)) return null
  return categories.find(([,pattern])=>pattern.test(head))?.[0] ?? 'other'
}

// Match identical bounded arguments, including the read range, within a
// single turn. Discard all equality witnesses at the turn boundary.
function operation(name,input) {
  if (!token(name)) return null
  if (typeof input === 'string') {
    if (input.length > 4096) return null
    try { input = JSON.parse(input) } catch { return null }
  }
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null
  let args
  // A malformed or overly deep optional tool block must never suppress a
  // valid usage record on the same line.
  try { args = JSON.stringify(input) } catch { return null }
  if (args.length > 4096) return null
  const path = input.file_path ?? input.path ?? input.filePath
  const command = input.command ?? input.cmd
  const read = (['Read','read_file','readFile'].includes(name) && typeof path === 'string' && !!path) ||
    (['exec_command','shell_command','Bash'].includes(name) && typeof command === 'string' &&
      /^\s*(?:cat|head|tail|sed\s+-n)\s+[^&|;<>$`\r\n]+$/.test(command))
  return {key:digest(name,args),read}
}

function kindOf(name) {
  if (['Read','read_file','readFile','view_image'].includes(name)) return 'read'
  if (['Write','Edit','MultiEdit','write_file','apply_patch'].includes(name)) return 'write'
  if (['Bash','exec_command','shell','shell_command'].includes(name)) return 'shell'
  if (['Glob','Grep','grep_files','list_dir','search_files'].includes(name)) return 'search'
  if (['WebSearch','WebFetch','web_search','web_fetch'].includes(name)) return 'web'
  if (['Agent','Task','spawn_agent','multi_agent_v1.spawn_agent','followup_task'].includes(name)) return 'agent'
  return 'other'
}

function outcome(result,kind) {
  let failure = result.is_error === true || result.success === false || result.status === 'failed'
  let success = result.is_error === false || result.success === true
  if (Number.isSafeInteger(result.exit_code)) {
    failure ||= result.exit_code !== 0
    success ||= result.exit_code === 0
  }
  // Only inspect the anchored status line in a shell result. A custom
  // tool's text (even a copy of the wrapper) is not an exit code.
  if (kind === 'shell' && typeof result.output === 'string') {
    const status = /^(?:Chunk ID: [^\n]+\n)?(?:Wall time: [^\n]+\n)?(?:Process exited with code|Exit code:) (-?\d{1,10})\r?\n/.exec(result.output.slice(0,512))
    if (status) {
      failure ||= Number(status[1]) !== 0
      success ||= Number(status[1]) === 0
    }
  }
  if (failure && success) return 'conflict'
  return failure ? 'failure' : success ? 'success' : 'unknown'
}

const time = s => token(s) && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/.test(s)
  ? Date.parse(s) : NaN
const inferredTime = (line,p) => line.timestamp_source==='archive_page' || p.timestamp_source==='archive_page' ||
  line.archiveTime===true || p.archiveTime===true

function loggedTime(value) {
  const at=time(value)
  if (!Number.isFinite(at)) return NaN
  const day=value.slice(0,10)
  return new Date(day).toISOString().startsWith(day) ? at : NaN
}

function declaredMs(p) {
  const d = p.duration
  let n = p.duration_ms
  if (n!==undefined && !Number.isFinite(n)) return
  if (n!==undefined && d!==undefined && Math.round(n)!==declaredMs({duration:d})) return
  if (n===undefined) {
    if (typeof d==='string' && d.length<=64) {
      const match = /^(\d+(?:\.\d+)?)(ms|s)?$/.exec(d.trim())
      if (match) n = Number(match[1]) * (match[2]==='s' ? 1000 : 1)
    } else if (Number.isSafeInteger(d?.secs) && d.secs>=0 &&
      Number.isSafeInteger(d.nanos) && d.nanos>=0 && d.nanos<1e9) n=d.secs*1000+d.nanos/1e6
  }
  if (Number.isFinite(n) && n<=timingLimit && Math.round(n)>0) return Math.round(n)
}

// Kept for one active task only. An absent/malformed tool endpoint is not
// evidence of zero waiting, and wall-clock time is not provider duration.
class TaskTiming {
  calls = new Map()
  intervals = []
  pendingMCP = new Set()
  constructor(start) { this.start=start }

  tool(item,event,p,timestamp) {
    if (this.unknown) return
    const output = item && (p.type==='function_call_output' || p.type==='custom_tool_call_output')
    const call = item && (p.type==='function_call' || p.type==='custom_tool_call')
    if (event && p.type==='mcp_tool_call_begin') {
      if (!token(p.call_id) || this.pendingMCP.size>=1024 || !Number.isFinite(loggedTime(timestamp))) this.unknown=true
      else this.pendingMCP.add(digest(p.call_id))
    } else if (event && p.type==='mcp_tool_call_end') {
      const end=loggedTime(timestamp), ms=declaredMs(p)
      if (!Number.isFinite(end) || !ms || this.intervals.length>=1024) this.unknown=true
      else this.intervals.push([end-ms,end])
      if (token(p.call_id)) this.pendingMCP.delete(digest(p.call_id))
    } else if (call || output) {
      const at=loggedTime(timestamp)
      if (!token(p.call_id) || !Number.isFinite(at)) { this.unknown=true; return }
      const key=digest(p.call_id), prior=this.calls.get(key)
      if (call) {
        if (!prior && this.calls.size<1024) this.calls.set(key,{type:p.type,start:at})
        else if (prior?.start!==at || prior.type!==p.type) this.unknown=true
      } else if (!prior || prior.type+'_output'!==p.type || at<=prior.start || at-prior.start>timingLimit ||
          prior.end!==undefined && prior.end!==at) this.unknown=true
      else prior.end=at
    } else if (event && ['exec_command_begin','exec_command_end','patch_apply_begin','patch_apply_end'].includes(p.type)) {
      // The command event is a mirror, not a second timed tool call.
      if (!token(p.call_id) || !this.calls.has(digest(p.call_id)) || !Number.isFinite(loggedTime(timestamp))) this.unknown=true
    } else if (item && typeof p.type==='string' && /_call(?:_output)?$/.test(p.type)) this.unknown=true
  }

  complete(p,timestamp) {
    const ms=declaredMs(p)
    this.end=loggedTime(timestamp)
    const elapsed=this.end-this.start
    if (!(elapsed>=0)) { this.invalid=true; return }
    if (!ms || Math.abs(elapsed-ms)>1000) return
    this.turnMs=ms
    if (this.unknown || this.pendingMCP.size) return
    for (const {start,end} of this.calls.values()) {
      if (end===undefined) return
      this.intervals.push([start,end])
    }
    const stop=this.start+ms
    let cursor=this.start,wait=0
    for (const [start,end] of this.intervals.sort((a,b)=>a[0]-b[0])) {
      const left=Math.max(cursor,start),right=Math.min(end,stop)
      if (right>left) { wait+=right-left; cursor=right }
    }
    if (wait || !this.intervals.length) this.toolWaitMs=wait
  }
}

class Operations {
  seen = new Map()
  attempts = new Map()
  signalKeys = new Set()
  lastStart = -Infinity

  sequence() {
    if (this.unordered || !this.seen.size || this.seen.size > operationLimit) return
    return [...this.seen.values()].map(op=>op.kind+':'+op.outcome).join(',')
  }

  begin(turn,id,name,input,timestamp) {
    if (!token(id) || !token(name)) { this.unordered = true; return }
    const kind = kindOf(name), key = digest(id)
    const seen = this.seen.get(key)
    if (seen) {
      if (seen.kind !== kind) this.unordered = true
      return
    }
    // Never evict an identity and count a later replay as a fresh call.
    if (this.seen.size >= 1024) { turn.incomplete = true; return }
    const at = time(timestamp)
    if (!(at >= this.lastStart)) this.unordered = true
    this.lastStart = at
    const op = operation(name,input)
    const prior = op && this.attempts.get(op.key)
    if (prior?.outcome === 'failure' && prior.end <= at) {
      turn.retries++
      prior.retried = true
    }
    if (op?.read) {
      turn.reads++
      if (prior) turn.repeatedReads++
    }
    const status = {kind,at,outcome:'unknown'}
    this.seen.set(key,status)
    if (op) this.attempts.set(op.key,status)
  }

  end(turn,id,result,timestamp) {
    if (!token(id)) return
    const status = this.seen.get(digest(id)), at = time(timestamp)
    if (!status || status.conflict || !(at >= status.at)) return
    const next = outcome(result,status.kind)
    if (next === 'unknown' || next === status.outcome) return
    // Mirrors can fill in a missing status. Contradictory mirrors must
    // retract any earlier failure (and its inferred retry), in either order.
    if (next === 'conflict' || status.outcome !== 'unknown') {
      if (status.outcome === 'failure') turn.failures--
      if (status.retried) turn.retries--
      status.conflict = true
      status.outcome = 'unknown'
      return
    }
    status.outcome = next
    status.end = at
    if (next === 'failure') turn.failures++
  }

  signal(turn,field,at,attempt) {
    if (!Number.isFinite(time(at))) return
    const key = digest(field,at,Number.isSafeInteger(attempt) ? attempt : null)
    if (this.signalKeys.has(key)) return
    if (this.signalKeys.size >= 1024) { turn.incomplete = true; return }
    this.signalKeys.add(key)
    turn[field]++
  }
}

// For tied times, keep only adjacent constraints in each file. A repeated
// turn is one vertex across files, so ABC and CD imply A < B < C < D in
// either scan order. Cycles and their dependent ties stay unassigned.
function orderedTurns(observations,groups) {
  const previous = new Map()
  let file
  for (const observation of observations) {
    const turn = observation.original ?? observation
    if (!turn.rows || turn.incomplete || turn.disputed) continue
    if (file !== observation.file) { file = observation.file; previous.clear() }
    const key = turn.rows[0].session+'#'+turn.first
    const prior = previous.get(key)
    if (prior && prior !== turn) {
      prior.next ??= []
      prior.next.push(turn)
      turn.incoming = (turn.incoming ?? 0)+1
    }
    previous.set(key,turn)
  }
  const ready = groups.filter(g=>!g.incoming && !g.disputed && !g.incomplete)
  for (let i=0;i<ready.length;i++) {
    const turn = ready[i]
    turn.position = i
    if (turn.next) for (const next of turn.next) if (--next.incoming === 0) ready.push(next)
  }
  return ready.sort((a,b)=>a.first<b.first?-1:a.first>b.first?1:a.position-b.position)
}

export class TurnEvidence {
  constructor(source) {
    this.source = source
    this.groups = []
    this.file = 0
  }

  beginFile() {
    this.reset()
    this.file++
  }

  reset() {
    if (this.turn) {
      if (this.chain?.pending.size) this.turn.incomplete = true
      this.turn.toolSequence = this.operations.sequence()
      if (this.turnID) this.turn.proof = digest(this.turnID)
      if (this.timing && !this.timing.invalid && (!this.timing.legacy || this.timing.closed)) {
        const {turnMs,toolWaitMs,start,end}=this.timing
        this.turn.timing={start,end,turnMs,toolWaitMs}
      }
    }
    this.timing=null
    this.turn = this.operations = this.turnID = this.session = this.chain = null
    this.suppressed = false
  }

  gap() {
    if (this.turn) this.turn.incomplete = true
    this.reset()
    this.suppressed = true
  }

  start(id,session) {
    this.reset()
    this.turnID = token(id) ? id : null
    this.session = session
    this.turn = {ids:new Set(),task:null,retries:0,failures:0,reads:0,repeatedReads:0}
    this.operations = new Operations()
  }

  get hasSnapshot() {return this.timing?.hasSnapshot===true}

  link(key,reliable=true) {
    if (!this.turn) return
    if (!this.turn.ids.size) {
      this.turn.file = this.file
      this.groups.push(this.turn)
    }
    this.turn.ids.add(this.source.eventID(key))
    if (this.timing && key[0]!=='response') {
      this.timing.legacy=true
      this.timing.hasSnapshot=key[0]==='snapshot'
      if (!reliable) this.timing.invalid=true
    }
  }

  codex(line) {
    const p = line.payload
    if (!p) return
    const event = line.type === 'event_msg'
    const item = line.type === 'response_item'
    if (item && p.turn_id != null && this.turnID && p.turn_id !== this.turnID) return
    if (event && (p.type === 'task_complete' || p.type === 'turn_aborted')) {
      if (this.turnID && token(p.turn_id) && p.turn_id !== this.turnID) this.gap()
      else {
        if (this.timing && p.type==='task_complete' && p.turn_id===this.turnID && !inferredTime(line,p)) {
          this.timing.closed=true
          this.timing.complete(p,line.timestamp)
        } else this.timing=null
        this.reset()
      }
      return
    }
    if (event && p.type === 'task_started') {
      this.start(p.turn_id)
      this.turn.started = true
      const at=loggedTime(line.timestamp)
      if (this.turnID && Number.isFinite(at)) this.timing=new TaskTiming(at)
    }
    else if (!this.suppressed && token(p.turn_id) && (line.type === 'turn_context' || line.type === 'token_usage_record' || event)) {
      if (!this.turn || this.turnID && this.turnID !== p.turn_id) this.start(p.turn_id)
      else this.turnID = p.turn_id
    }
    // Some releases mirror a user message as both event_msg and response_item.
    let task
    if (event && p.type === 'user_message') task = category(p.message)
    if (item && p.type === 'message' && p.role === 'user') {
      task = Array.isArray(p.content) ? p.content.filter(b=>b?.type === 'input_text')
        .map(b=>category(b.text)).find(Boolean) : category(p.content)
    }
    if (task) {
      if (!this.turn || this.turn.ids.size && !this.turn.started && !token(p.turn_id)) this.start()
      this.turn.task ??= task
    }
    const turn = this.turn
    if (!turn) return
    if (this.timing) {
      if (inferredTime(line,p)) this.timing.invalid=true
      else this.timing.tool(item,event,p,line.timestamp)
    }
    if (item && (p.type === 'function_call' || p.type === 'custom_tool_call'))
      this.operations.begin(turn,p.call_id,p.name,p.arguments,line.timestamp)
    if ((item && (p.type === 'function_call_output' || p.type === 'custom_tool_call_output')) ||
        (event && (p.type === 'exec_command_end' || p.type === 'patch_apply_end')))
      this.operations.end(turn,p.call_id,p,line.timestamp)
    if (event && p.type === 'error') this.operations.signal(turn,'failures',line.timestamp)
    if (event && (p.type === 'retry' || p.type === 'stream_error' && p.will_retry === true))
      this.operations.signal(turn,'retries',line.timestamp,p.attempt)
  }

  claude(line) {
    if (line.isSidechain) return
    if (!token(line.sessionId)) {
      if (line.type === 'assistant' || line.type === 'user') this.gap()
      return
    }
    if (this.session !== line.sessionId) this.reset()
    if (line.isMeta || line.isCompactSummary) return
    const {type,message,attachment} = line
    const at = time(line.timestamp)
    const uuid = token(line.uuid) ? digest(line.uuid) : null
    const parent = token(line.parentUuid) ? digest(line.parentUuid) : null
    const queued = type === 'attachment' && attachment?.type === 'queued_command' && attachment.commandMode === 'prompt'
    const content = queued ? attachment.prompt : message?.content
    const blocks = Array.isArray(content) ? content : []
    const result = type === 'user' && blocks.some(b=>b?.type === 'tool_result')
    if (queued || type === 'user' && message?.role === 'user' && !result) {
      const origin = queued ? attachment : line
      if (origin.isMeta || (origin.origin?.kind ?? 'human') !== 'human') return
      const text = Array.isArray(content) ? blocks.find(b=>b?.type==='text' && category(b.text))?.text : content
      const task = category(text)
      if (!task || queued && (!uuid || /^(?:<ide_|<system-reminder|\/[a-z][\w:.-]*(?:\s|$))/.test(text.trimStart()))) return
      if (line.uuid != null && (!uuid || !Number.isFinite(at))) { this.gap(); return }
      this.start(line.uuid,line.sessionId)
      this.turn.task = task
      this.chain = {start:at,last:uuid,attachments:new Set(),replies:new Set(),pending:new Set()}
      return
    }
    const turn = this.turn, chain = this.chain
    if (!turn) return
    if (line.type === 'system' && (line.subtype === 'api_retry' ||
        line.subtype === 'api_error' && Number.isSafeInteger(line.retryAttempt) && line.retryAttempt > 0))
      this.operations.signal(turn,'retries',line.timestamp,line.retryAttempt ?? line.attempt)
    // Only a direct descendant, an attachment in the current chain, or
    // a tool return from the same streamed assistant can extend this turn.
    const linked = parent && (parent === chain.last || chain.attachments.has(parent))
    if (type === 'attachment') {
      if (linked && uuid && at >= chain.start && chain.attachments.size < 64 && attachment?.type !== 'queued_command')
        chain.attachments.add(uuid)
      return
    }
    if (message?.role !== type || type !== 'assistant' && !result) return
    if (at < chain.start || line.parentUuid != null &&
        (!this.turnID || !linked && !(result && chain.replies.has(parent)))) { this.gap(); return }
    chain.last = uuid
    chain.attachments.clear()
    if (type === 'assistant' && token(message.id)) {
      const id = digest(message.id)
      if (chain.reply !== id) chain.replies.clear()
      chain.reply = id
      if (uuid && chain.replies.size < 64) chain.replies.add(uuid)
      if (message.usage?.output_tokens === 0 && message.stop_reason == null) chain.pending.add(id)
      if (message.usage?.output_tokens > 0) chain.pending.delete(id)
    }
    for (const block of blocks) {
      if (line.type === 'assistant' && block?.type === 'tool_use')
        this.operations.begin(turn,block.id,block.name,block.input,line.timestamp)
      if (line.type === 'user' && block?.type === 'tool_result')
        this.operations.end(turn,block.tool_use_id,block,line.timestamp)
    }
    return type === 'assistant'
  }

  finish(excludedSessions,timingExcluded) {
    this.reset()
    // Resolve archives, stream prefixes and legacy/modern overlap against the
    // reader's final deduplicated rows. Never drop usage for a metadata dispute.
    const owners = new Map(), groups = []
    for (const group of this.groups) {
      if ([...group.ids].some(id=>this.source.conflicts.has(id))) continue
      const rows = [...group.ids].map(id=>this.source.rows.get(id))
      // A discarded measurement (e.g. a legacy counter superseded by
      // response IDs) leaves a fragment, not a smaller complete turn.
      if (!rows.length || rows.some(r=>!r) || rows.every(r=>r.auxiliary) || excludedSessions?.has(rows[0].session)) continue
      const matches = new Set(rows.map(r=>owners.get(r.id)).filter(Boolean))
      if (!matches.size) {
        group.rows = rows
        groups.push(group)
        for (const row of rows) owners.set(row.id,group)
        continue
      }
      const [prior] = matches
      if (matches.size > 1 || prior.rows.length !== rows.length ||
          ['reads','repeatedReads','failures','retries'].some(field=>prior[field] !== group[field]) ||
          prior.proof && group.proof && prior.proof !== group.proof ||
          !rows.every(r=>owners.has(r.id)) || prior.task && group.task && prior.task !== group.task) {
        for (const match of matches) match.disputed = true
        continue
      }
      prior.task ??= group.task
      group.original = prior
      prior.proof ??= group.proof
      prior.incomplete &&= group.incomplete
      if (JSON.stringify(prior.timing)!==JSON.stringify(group.timing) ||
          rows.some((r,i)=>prior.rows[i]!==r)) prior.timing=undefined
      if (prior.toolSequence !== group.toolSequence) prior.toolSequence = undefined
    }
    // A turn replayed across disjoint file fragments has no defensible
    // operation order. Number the remaining turns by time, not directory order.
    const proofs = new Map(), numbers = new Map()
    for (const group of groups) {
      const {rows,proof} = group
      group.first = rows.reduce((min,r)=>r.at<min?r.at:min,rows[0].at)
      if (!proof) continue
      const key = rows[0].session+'#'+proof
      const other = proofs.get(key)
      if (other) other.disputed = group.disputed = true
      else proofs.set(key,group)
    }
    for (const group of orderedTurns(this.groups,groups)) {
      const {rows,task,retries,failures,reads,repeatedReads} = group
      const {session} = rows[0]
      if (!session || rows.some(r=>r.session !== session)) continue
      const turn = (numbers.get(session) ?? 0)+1
      numbers.set(session,turn)
      for (const row of rows) Object.assign(row,{turn,turnSize:rows.length,task:task ?? 'other',
        retries:0,failures:0,reads:0,repeatedReads:0})
      // Count each signal once. Only complete groups are used by insights().
      const primary = rows.find(r=>!r.auxiliary)
      Object.assign(primary,{retries,failures,reads,repeatedReads})
      if (group.timing && !timingExcluded?.has(session) &&
          rows.every(r=>r.tool==='codex' && !r.archiveTime && time(r.at)>=group.timing.start &&
            time(r.at)<=(group.timing.end??Infinity))) {
        const {turnMs,toolWaitMs,start}=group.timing
        const declared=turnMs!==undefined && rows.every(r=>time(r.at)<=start+turnMs)
        const gaps=rows.map((r,i)=>i ? time(r.at)-time(rows[i-1].at) : null)
        // Millisecond storage cannot distinguish an adjacent millisecond
        // from a submillisecond interval straddling a rounding boundary.
        const ordered=gaps.every((ms,i)=>!i || ms>1 && ms<=timingLimit)
        for (const [i,r] of rows.entries()) {
          if (ordered) {
            r.checkpointIndex=i+1
            if (i) r.checkpointMs=gaps[i]
          }
          if (declared) r.turnMs=turnMs
          if (declared && toolWaitMs!==undefined) r.toolWaitMs=toolWaitMs
        }
      }
      // Source.result sets call flags after finish(). Omit cumulative deltas
      // and unconfirmed Claude stream prefixes before producing a snapshot.
      if (group.toolSequence && rows.every(r=>r.auxiliary || r.stableID && (r.tool==='codex' || r.output>0)))
        primary.toolSequence = group.toolSequence
    }
  }
}
