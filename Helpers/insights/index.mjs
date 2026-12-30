import { t as tr, UserError } from '../language.mjs'
// Snapshots are untrusted. Do not let a task title or a provider-supplied
// property bag become part of the portable event, including via re-export.
export const taskNames = Object.freeze({
  get fix(){return tr('修复', 'Bug fix')},
  get feature(){return tr('开发', 'Feature')},
  get refactor(){return tr('重构', 'Refactoring')},
  get test(){return tr('测试', 'Testing')},
  get review(){return tr('审查', 'Code review')},
  get research(){return tr('调研', 'Research')},
  get docs(){return tr('文档', 'Documentation')},
  get other(){return tr('未分类', 'Unclassified')}
})
export const operationNames = Object.freeze({
  get read(){return tr('读取', 'Read')},
  get write(){return tr('写入', 'Write')},
  get shell(){return tr('终端命令', 'Shell command')},
  get search(){return tr('搜索', 'Search')},
  get web(){return tr('网页', 'Web')},
  get agent(){return tr('代理工具', 'Agent')},
  get other(){return tr('其他工具', 'Other tool')}
})
export const outcomeNames = Object.freeze({
  get success(){return tr('成功', 'Succeeded')},
  get failure(){return tr('失败', 'Failed')},
  get unknown(){return tr('结果未知', 'Unknown result')}
})
export const operationLimit = 128
export const timingLimit = 604_800_000
export const timingKeys = Object.freeze(['checkpointIndex','checkpointMs','turnMs','toolWaitMs'])
const duration = (n,min=1) => Number.isSafeInteger(n) && n >= min && n <= timingLimit
const counters = ['retries','failures','reads','repeatedReads']
const count = n => Number.isSafeInteger(n) && n >= 0 && n <= 100_000_000

// One compact string on the same primary record as the counters. Only the
// fixed vocabulary can cross the snapshot boundary, never provider objects.
function operationDetails(sequence,failures) {
  if (typeof sequence !== 'string' || !sequence || sequence.length > 16*operationLimit) return null
  const items = sequence.split(',')
  if (items.length > operationLimit) return null
  const details = []
  for (const item of items) {
    const [kind,outcome,extra] = item.split(':')
    if (extra !== undefined || !Object.hasOwn(operationNames,kind) || !Object.hasOwn(outcomeNames,outcome)) return null
    if (outcome === 'failure' && --failures < 0) return null
    details.push({kind,outcome})
  }
  return details
}

export function insightFields(row) {
  const claude = row.tool === 'claude' || row.tool === 'Claude Code'
  if (!claude && row.tool !== 'codex' && row.tool !== 'Codex') return {}
  const fields = {}
  if (claude && row.claudeSidechain === true) fields.claudeSidechain = true
  if (claude && row.auxiliary === true) Object.assign(fields,{auxiliary:true,call:false})
  else if (row.call === true && (!claude || row.output > 0)) fields.call = true
  const primary = fields.call && !row.auxiliary && !row.cumulative && !row.archiveTime && row.timestamp_source !== 'archive_page'
  if (!claude && primary && typeof row.subagent === 'boolean') fields.subagent = row.subagent
  if (!count(row.turn) || !row.turn || !count(row.turnSize) || !row.turnSize ||
      typeof row.task !== 'string' || !Object.hasOwn(taskNames,row.task) ||
      !counters.every(k=>count(row[k])) || row.repeatedReads > row.reads) return fields
  Object.assign(fields,{turn:row.turn,turnSize:row.turnSize,task:row.task})
  for (const key of counters) fields[key] = fields.auxiliary ? 0 : row[key]
  if (primary && operationDetails(row.toolSequence,row.failures)) fields.toolSequence = row.toolSequence
  if (!claude && !row.auxiliary && !row.subagent && !row.archiveTime && row.timestamp_source !== 'archive_page') {
    // A measured legacy checkpoint is useful even when it cannot prove an
    // individual API call. Never promote it to call evidence.
    if (duration(row.checkpointIndex) && row.checkpointIndex <= row.turnSize &&
        (row.checkpointIndex===1 ? row.checkpointMs===undefined : duration(row.checkpointMs,2))) {
      fields.checkpointIndex = row.checkpointIndex
      if (row.checkpointIndex>1) fields.checkpointMs = row.checkpointMs
    }
    if (duration(row.turnMs)) {
      fields.turnMs = row.turnMs
      if (duration(row.toolWaitMs,0) && row.toolWaitMs <= row.turnMs) fields.toolWaitMs = row.toolWaitMs
    }
  }
  return fields
}

function plus(a,b) {
  if (a == null || b == null) return null
  if (!Number.isSafeInteger(a+b) || a+b < 0) throw new UserError(tr('用量数字无效或超出范围', 'Usage is invalid or out of range.'))
  return a+b
}

// Same baseline as SessionLedger. An unusual volume alone says nothing about
// a task's usefulness, duration or the presence of a retry loop.
function outlier(totals) {
  if (totals.length < 5 || totals.includes(null)) return null
  totals.sort((a,b)=>a-b)
  const median = totals[(totals.length-1)>>1]/2 + totals[totals.length>>1]/2
  const total = totals.at(-1)
  return median > 0 && total >= 10_000 && total >= 3*median ?
    {total,median,multiple:total/median} : null
}

function empty() {
  return {turns:0,total:0,retries:0,failures:0,reads:0,repeatedReads:0}
}
function add(target,turn) {
  target.turns++
  for (const key of ['total',...counters]) target[key] = plus(target[key],turn[key])
}

// Use the same ownership check for analysis, session details and re-export.
// A sequence may have weaker evidence than the counters. Reject only that
// optional detail if it is split across records or any call is unconfirmed.
function claim(turn,row,f) {
  if (!turn.records) Object.assign(turn,{task:f.task,size:f.turnSize,records:0})
  turn.records++
  if (turn.task !== f.task || turn.size !== f.turnSize) turn.partial = true
  if (!f.auxiliary) turn.main = true
  const hasCounts = counters.some(k=>f[k]>0)
  if (hasCounts) {
    if (turn.counted || f.repeatedReads >= f.reads && f.repeatedReads > 0) turn.partial = true
    turn.counted = true
    for (const key of counters) turn[key] = f[key]
  }
  if (hasCounts || f.toolSequence) {
    if (turn.owner) turn.skipSequence = true
    turn.owner = true
    turn.sequence = f.toolSequence
  }
  if (row.archiveTime || row.cumulative || !f.call && !f.auxiliary) turn.skipSequence = true
}

const complete = turn => turn?.main && !turn.partial && turn.records === turn.size

// The caller has grouped selected, normalized records by tool, session and turn.
export function sessionEvidence(rows) {
  const turn = empty()
  for (const row of rows) claim(turn,row,row)
  if (!complete(turn)) return null
  const {task,retries,failures,reads,repeatedReads} = turn
  const operations = turn.skipSequence ? null : operationDetails(turn.sequence,failures)
  return {task,retries,failures,reads,repeatedReads,operations}
}

// Check the entire selected turn. Checkpoint order and the task's declared
// duration are independent facts; losing either need not discard the other.
export function timingEvidence(rows) {
  const first = rows[0]
  if (first?.tool !== 'codex' || !first.session || !first.turn || first.turnSize !== rows.length ||
      rows.some(r=>r.tool !== first.tool || r.session !== first.session || r.turn !== first.turn ||
        r.archiveTime || r.timestamp_source === 'archive_page' || r.auxiliary || r.subagent) ||
      !sessionEvidence(rows)) return null
  let earliest=Infinity,latest=-Infinity
  for (const r of rows) {
    const at=Date.parse(r.at)
    if (!Number.isFinite(at)) return null
    earliest=Math.min(earliest,at)
    latest=Math.max(latest,at)
  }
  const turnMs = duration(first.turnMs) && latest-earliest<=first.turnMs &&
    rows.every(r=>r.turnMs===first.turnMs) ? first.turnMs : null
  const toolWaitMs = turnMs && duration(first.toolWaitMs,0) && first.toolWaitMs<=turnMs &&
    rows.every(r=>r.toolWaitMs===first.toolWaitMs &&
      (r.toolWaitMs>0 || !r.reads && !r.toolSequence)) ? first.toolWaitMs : null
  let ordered = new Array(rows.length)
  for (const r of rows) {
    const index = r.checkpointIndex
    if (!duration(index) || index>rows.length || ordered[index-1]) { ordered=null; break }
    ordered[index-1] = r
  }
  if (ordered?.some((r,i)=>i===0 ? r.checkpointMs!==undefined :
      !duration(r.checkpointMs,2) || Date.parse(r.at)-Date.parse(ordered[i-1].at)!==r.checkpointMs)) ordered=null
  return ordered || turnMs ? {turnMs,toolWaitMs,ordered} : null
}

// Imported snapshots may contain only a slice of a turn. Clear unsupported
// facts once on ingestion, so a second export cannot revive them.
export function restrictTiming(events) {
  if (!events.some(r=>r.checkpointIndex!==undefined || r.turnMs!==undefined)) return
  const groups = new Map()
  for (const row of events) {
    if (row.tool!=='codex' || !row.turn) continue
    const id = JSON.stringify([row.tool,row.session,row.turn])
    if (!groups.has(id)) groups.set(id,[])
    groups.get(id).push(row)
  }
  for (const rows of groups.values()) {
    const timing = timingEvidence(rows)
    for (const r of rows) {
      if (!timing?.ordered) { delete r.checkpointIndex; delete r.checkpointMs }
      if (timing?.turnMs==null) delete r.turnMs
      if (timing?.toolWaitMs==null) delete r.toolWaitMs
    }
  }
}

// Return a per-record projector, so CLI export can stream even a large file.
// An incomplete selection retains independently proven call types only.
export function exportEvidence(rows) {
  const groups = new Map()
  const key = row => row.turn && row.session ? JSON.stringify([row.tool,row.session,row.turn]) : null
  for (const row of rows) {
    const id = key(row)
    if (!id) continue
    if (!groups.has(id)) groups.set(id,{})
    claim(groups.get(id),row,row)
  }
  return row=>{
    const group = groups.get(key(row))
    const evidence = insightFields(complete(group) ? row : {...row,turn:undefined})
    if (group?.skipSequence) delete evidence.toolSequence
    return evidence
  }
}

// Inputs come from select(). A model or date filter can select only part of a
// turn. Never turn that surviving fragment into a single-model observation.
export function insights(events,{net=false,incomplete=false}={}) {
  const sessions = new Map(), turns = new Map()
  const excluded = {mixed:0,unknown:0,partial:0,unclassified:0,detail:0}
  let unassigned = 0
  for (const e of events) {
    const amount = net ? (e.cacheRead == null ? null : e.total-e.cacheRead) : e.total
    if (!e.session) { unassigned++; continue }
    const session = JSON.stringify([e.tool,e.session])
    sessions.set(session,plus(sessions.has(session) ? sessions.get(session) : 0,amount))
    const f = insightFields(e)
    if (!f.turn) { unassigned++; continue }
    const key = session+'#'+f.turn
    if (!turns.has(key)) turns.set(key,{...empty(),models:new Set()})
    const turn = turns.get(key)
    claim(turn,e,f)
    if (!e.model || e.selected) turn.unknown = true
    else turn.models.add(e.model)
    turn.total = plus(turn.total,amount)
  }

  const tasks = new Map(), comparisons = new Map(), summary = empty()
  for (const t of turns.values()) {
    if (!complete(t)) { excluded.partial++; continue }
    add(summary,t)
    if (!tasks.has(t.task)) tasks.set(t.task,{task:t.task,...empty()})
    add(tasks.get(t.task),t)
    // Every measured contribution (including an advisor) must be attributable
    // to the same actual model before the whole turn can be compared.
    if (t.models.size > 1) { excluded.mixed++; continue }
    if (t.unknown || !t.models.size) { excluded.unknown++; continue }
    if (t.task === 'other') { excluded.unclassified++; continue }
    if (t.total == null) { excluded.detail++; continue }
    const [model] = t.models, key = JSON.stringify([t.task,model])
    if (!comparisons.has(key)) comparisons.set(key,{task:t.task,model,...empty()})
    add(comparisons.get(key),t)
  }
  if (!summary.turns) for (const key of counters) summary[key] = null
  const peak = incomplete ? null : outlier([...sessions.values()])
  const recommendations = []
  if (summary.retries) recommendations.push(tr('检查重试前的失败原因，确认问题已解决再继续。', 'Check what failed and fix it before retrying.'))
  else if (summary.failures) recommendations.push(tr('核对失败的操作，检查权限、依赖和输入条件。', 'Check the permissions, dependencies and inputs for the failed operation.'))
  if (summary.repeatedReads) recommendations.push(tr('确认重复读取的范围是否有变化，内容未变时可复用上次结果。', 'If the same section hasn’t changed, reuse the previous read.'))
  if (peak) recommendations.push(tr('最高用量的会话明显高于中位数，结合任务规模和产出核对。', 'The busiest session used far more than the median. Check its task size and output.'))
  return {...summary,total:summary.turns ? summary.total : null,net,incomplete,
    sessions:sessions.size,unassigned,outlier:peak,excluded,recommendations,
    tasks:[...tasks.values()].sort((a,b)=>(b.total??-1)-(a.total??-1)),
    comparisons:[...comparisons.values()].map(r=>({...r,perTurn:r.total/r.turns}))
      .sort((a,b)=>a.task.localeCompare(b.task) || a.model.localeCompare(b.model))}
}
