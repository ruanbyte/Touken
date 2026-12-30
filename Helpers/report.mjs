import { t as tr, UserError } from './language.mjs'
// All consumers use the same normal form. Input is *exclusive* of both cache buckets.
import { lstat,open } from 'node:fs/promises'
import { constants } from 'node:fs'
import { insightFields, restrictTiming, timingKeys } from './insights/index.mjs'
import { gitFields } from './git/evidence.mjs'
import { parseImportedJSON, reconcileBilling, routeFor } from './readers/core.mjs'

export const names = Object.freeze({codex:'Codex',claude:'Claude Code',grok:'Grok Build',
  gemini:'Gemini CLI',antigravity:'Antigravity',opencode:'OpenCode',copilot:'GitHub Copilot',
  cline:'Cline',kilo:'Kilo Code'})
const aliases = new Map(Object.entries(names).flatMap(([id,name]) => [[id,id],[name,id]]))
const parts = ['input','cacheRead','cacheWrite','output']
const normalized = Symbol('validated')
export const agentNames=Object.freeze({
  get main(){return tr('Codex 主会话', 'Codex main session')},
  get subagent(){return tr('Codex 子代理', 'Codex subagent')},
  get unknown(){return tr('未识别', 'Unknown')}
})

// A missing worker flag on a legacy snapshot is not evidence of a main
// session. This is independent of whether a row is a billable API call.
export function agentRole(e) {
  if(e.tool!=='codex'||e.call!==true||e.archiveTime||e.cumulative||e.auxiliary) return 'unknown'
  return e.subagent===true?'subagent':e.subagent===false?'main':'unknown'
}
export function checkAgent(agent) {
  check(agent===undefined||typeof agent==='string'&&Object.hasOwn(agentNames,agent),
    tr('代理筛选仅支持 main、subagent 或 unknown', 'Use main, subagent or unknown for --agent.'))
}
// Keep authorization, whole-book costs, peer summaries and exports on the
// same definition of a narrowed input. Net and time zone are display options.
export function scoped(filters) {
  return ['tool','project','excludeProject','model','session','agent','from','until'].some(k=>filters[k]!==undefined)
}
export function includesSource(s,filters) {
  return (!filters.tool||s.tool===toolID(filters.tool)) &&
    (!filters.agent||filters.agent==='unknown'||s.tool==='codex')
}

function check(test, message=tr('用量文件格式有误', 'Invalid usage file format.')) {
  if (!test) throw new UserError(message,'source')
}
function number(n) {
  check(Number.isSafeInteger(n) && n>=0,tr('用量数字无效或超出范围', 'Usage is invalid or out of range.'))
  return n
}
function text(s) {
  return typeof s==='string' && s.trim() && s.length<=512 &&
    !/[\p{Cc}\u202A-\u202E\u2066-\u2069\\]|(?:^|\s|=|:|~)\/|\.\.\//u.test(s) ? s : null
}
export function toolID(tool) {
  check(aliases.has(tool),tr('不支持的工具', 'Unsupported tool.'))
  return aliases.get(tool)
}
function instant(s) {
  if (typeof s!=='string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/.test(s)) return NaN
  const ms=Date.parse(s), day=Date.parse(s.slice(0,10))
  return Number.isFinite(day) && new Date(day).toISOString().startsWith(s.slice(0,10)) ? ms : NaN
}
function activity(r,mac) {
  const tool=toolID(r.tool)
  const ms=instant(mac?r.timestamp_utc:r.at)
  check(Number.isFinite(ms),tr('记录时间无效', 'Invalid record timestamp.'))
  const fields = mac ? [r.uncached_input_tokens,r.cache_read_tokens,r.cache_write_tokens,r.output_tokens] : parts.map(k=>r[k])
  const total=number(mac?r.total_tokens:r.total)
  const rest=total-fields.reduce((sum,x)=>x==null?sum:number(sum+number(x)),0)
  check(rest>=0 && (!mac || r.unclassified_tokens==null || number(r.unclassified_tokens)===rest),tr('用量明细超过总量或与总量不符', 'Usage details don’t match the total.'))
  const model=text(r.model)
  check((r.timestamp_source===undefined || ['archive_page','logged'].includes(r.timestamp_source)) &&
    [r.archiveTime,r.cumulative].every(x=>x===undefined||typeof x==='boolean'),tr('用量时间或计数来源无效', 'Invalid timestamp or source for the token count.'))
  const archiveTime=r.timestamp_source==='archive_page'||r.archiveTime===true
  const cumulative=r.cumulative===true
  const selected=model!=null&&(mac?r.model_source==='selected':r.selected===true)
  // A delta can span several calls. Codex turn markers and tool outcomes
  // remain independent evidence even where the number of calls is unknown.
  // Only explicitly exported fields can carry native task evidence. In
  // particular never forward arbitrary options from an imported object.
  const t=mac && text(r.session_alias) ? r.turn_evidence : null
  const evidence=mac ? (archiveTime||cumulative&&tool!=='codex'?{}:insightFields({tool,output:fields[3],
      turn:t?.turn,turnSize:t?.turnSize,task:t?.task,retries:t?.retries,failures:t?.failures,
      reads:t?.reads,repeatedReads:t?.repeatedReads,
      checkpointIndex:t?.checkpointIndex,checkpointMs:t?.checkpointMs,turnMs:t?.turnMs,toolWaitMs:t?.toolWaitMs,
      toolSequence:!cumulative && t ? r.tool_sequence : undefined, cumulative,subagent:r.subagent,
      call:tool==='codex'&&r.call_evidence==='codex_response'||tool==='claude'&&r.call_evidence==='claude_message',
      auxiliary:tool==='claude'&&r.call_evidence==='claude_advisor'}))
    : cumulative&&tool!=='codex'?{}:insightFields(r)
  if(cumulative) delete evidence.call
  // Classification is not a payment, price or official entitlement. Do not
  // forward provider fields, account IDs or routing URLs from an imported row.
  if(r.billingConflict===true) evidence.billingConflict=true
  else {
    if(r.billing==='subscription'||r.billing==='metered') evidence.billing=r.billing
    const route=routeFor({route:r.route,model,archiveTime,cumulative,selected})
    if(route) evidence.route=route
  }
  if(tool==='claude' && evidence.turn && !archiveTime && !cumulative) {
    const lo=instant((mac?t:r)?.turnStart),hi=instant((mac?t:r)?.turnEnd)
    if(lo<=ms && ms<=hi) {
      evidence.turnStart=new Date(lo).toISOString()
      evidence.turnEnd=new Date(hi).toISOString()
    }
  }
  if((mac?r.project_ambiguous:r.projectAmbiguous)===true) evidence.projectAmbiguous=true
  if(tool==='claude'&&(mac?r.claude_sidechain:r.claudeSidechain)===true) evidence.claudeSidechain=true
  if(!mac && tool==='codex' && !archiveTime && !cumulative && r.stableID===true && r.ownerVerified===true && text(r.session))
    evidence.ownerVerified=true
  return {tool,id:mac?null:text(r.id),stableID:!mac&&r.stableID===true&&!!text(r.id),at:new Date(ms).toISOString(),project:text(r.project),
    session:text(mac?r.session_alias:r.session),model,selected,
    total,...Object.fromEntries(parts.map((k,i)=>[k,fields[i]??null])),unclassified:rest,
    archiveTime,cumulative,...evidence,...(!mac?gitFields(r):{})}
}

// Only a connector which has checked the active grant and official response
// may issue a reading. No field in a JSON file or usage log conveys this trust.
// scope binds the account and workspace, entitlement identifies the allowance
// within its provider, and period identifies a window independent of its label.
const connectorRows=new WeakSet(),snapshotQuotas=new WeakMap(),reportRows=new WeakSet()
export function connectorQuota(row) {
  const observation=Object.freeze({...row})
  connectorRows.add(observation)
  return observation
}
function withQuotas(data,rows) {
  if(!data.restricted&&Array.isArray(rows)) {
    const verified=rows.filter(q=>connectorRows.has(q))
    if(verified.length) snapshotQuotas.set(data,verified)
  }
  return data
}
export function isCurrentQuota(row,now=Date.now()) {
  return reportRows.has(row) && Date.parse(row.observedAt)<=now && now<Date.parse(row.expiresAt)
}
// Resolve recency before validity. A newer expired or unusable reading
// invalidates older ones. Ties must agree and keep the earlier deadline.
function latestQuota(a,b) {
  if(!a||a.time<b.time) return b
  if(a.time>b.time) return a
  return {...a,label:a.label<b.label?a.label:b.label,
    end:a.remaining===b.remaining&&a.reset===b.reset?Math.min(a.end,b.end):NaN}
}
function currentQuotas(rows,filter,now) {
  if(!rows) return []
  const plans=new Map(),result=[]
  for (const q of rows) {
    if(q.official!==true||q.verified!==true||q.detailOnly||q.estimated||!aliases.has(q.tool)||
      !text(q.scope)||!text(q.entitlement)||!text(q.period)) continue
    const time=instant(q.observedAt)
    if(!(time<=now)) continue
    const key=JSON.stringify([q.scope,q.entitlement,q.period]),tool=toolID(q.tool)
    if(!plans.has(key)) plans.set(key,new Map())
    const members=plans.get(key),remaining=q.remaining,label=text(q.label)
    const reset=q.resetAt==null?null:instant(q.resetAt)
    const end=label&&Number.isFinite(remaining)&&remaining>=0&&remaining<=100
      ? Math.min(instant(q.expiresAt),reset??Infinity) : NaN
    members.set(tool,latestQuota(members.get(tool),{time,end,remaining,label,reset}))
  }
  for(const members of plans.values()) {
    const latest=[...members.values()].reduce(latestQuota)
    if(!(latest.end>now)) continue
    // Each tool needs current proof of membership, even if another tool
    // supplied the newest percentage. Filter the resolved groups last.
    const tools=[...members.keys()].filter(tool=>members.get(tool).end>now).sort()
    if(filter&&!tools.includes(filter)) continue
    const end=Math.min(...tools.map(tool=>members.get(tool).end))
    const row=Object.freeze({tool:filter||tools[0],tools:Object.freeze(tools),
      label:latest.label,remaining:latest.remaining,observedAt:new Date(latest.time).toISOString(),
      expiresAt:new Date(end).toISOString(),resetAt:latest.reset===null?null:new Date(latest.reset).toISOString()})
    reportRows.add(row)
    result.push(row)
  }
  return result
}
export function normalize(raw) {
  if (raw?.[normalized]) {
    // A connector can attach fresh observations to a previously loaded
    // snapshot. Keep these private without reprocessing the usage history.
    if(!Object.hasOwn(raw,'quotas')) return raw
    const {quotas,...data}=raw
    return withQuotas(data,quotas)
  }
  const mac=Array.isArray(raw)
  const list=mac?raw:raw?.events
  check(Array.isArray(list) && (raw.schema==null || raw.schema==='token-preview/v1'))
  const events=[], byID=new Map()
  let duplicates=0
  for (const row of list) {
    const entry=activity(row,mac)
    if (entry.id) {
      const key=entry.tool+':'+entry.id
      const prior=byID.get(key)
      if (prior) {
        reconcileBilling(prior,entry)
        // Exclusions survive merging with older copies lacking these flags.
        for(const field of ['projectAmbiguous','claudeSidechain']) {
          if(entry[field]||prior[field]) entry[field]=prior[field]=true
        }
        // Optional attribution must agree whichever copy arrived first.
        const keys=Object.keys({...prior,...entry})
        for (const key of ['toolSequence','subagent','ownerVerified']) {
          if (entry[key]!==prior[key]) { delete prior[key];delete entry[key] }
        }
        if (timingKeys.some(k=>entry[k]!==prior[k])) {
          for (const key of timingKeys) { delete prior[key]; delete entry[key] }
        }
        check(keys.every(k=>k.startsWith('git')||entry[k]===prior[k]),tr('同一记录的用量或归属冲突，请重新读取来源', 'Conflicting usage or attribution for the same record. Read the source again.'))
        if(JSON.stringify(gitFields(entry))!==JSON.stringify(gitFields(prior))) {
          for(const k of Object.keys(gitFields(prior))) delete prior[k]
        }
        duplicates++
        continue
      }
      byID.set(key,entry)
    }
    events.push(entry)
  }
  restrictTiming(events)
  const sources=(raw.sources??[]).map(s=>{
    check(['ok','empty','missing','denied','partial','unsupported'].includes(s.status))
    return {tool:toolID(s.tool),status:s.status,count:number(s.count),
      ...(s.status==='partial'&&s.partialDetailsOnly===true?{partialDetailsOnly:true}:{})}
  })
  if (!sources.length) {
    // Native reports mark the affected tool's rows. Older exports marked
    // every row and therefore still conservatively mark every tool.
    const gaps=new Set()
    if(mac) for(const row of list) if(row.coverage_incomplete===true) gaps.add(toolID(row.tool))
    const counts=new Map()
    for(const e of events) counts.set(e.tool,(counts.get(e.tool)??0)+1)
    for(const [tool,count] of counts) {
      const coverageGap=gaps.has(tool)
      const missing=events.some(e=>e.tool===tool && parts.some(k=>e[k]==null))
      sources.push({tool,status:missing||coverageGap?'partial':'ok',count,...(missing&&!coverageGap?{partialDetailsOnly:true}:{})})
    }
  }
  const net=mac ? list.length>0 && list.every(r=>r.basis==='excluding_cache_read') : raw.net===true
  // Native arrays contain only the exported selection. Reopening them cannot
  // establish that an entire billing cycle or all projects were included.
  const restricted=mac || raw.restricted===true
  const captured=mac?NaN:instant(raw.capturedAt)
  const data={[normalized]:true,schema:'token-preview/v1',events,sources,duplicates,net,restricted,
    ...(Number.isFinite(captured)?{capturedAt:new Date(captured).toISOString()}:{})}
  return withQuotas(data,raw.quotas)
}

export async function loadSnapshot(file) {
  const before=await lstat(file)
  check(before.isFile(),tr('请选择本机 JSON 文件，不支持链接和设备文件', 'Choose a local JSON file. Links and device files aren’t supported.'))
  const handle=await open(file,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
  try {
    const stat=await handle.stat()
    check(stat.isFile() && stat.dev===before.dev && stat.ino===before.ino &&
      stat.size<=256*1024*1024,tr('文件已改变或超过 256 MB', 'The file changed or exceeds 256 MB.'))
    // Offline exports cannot establish a currently authenticated account.
    const contents=await handle.readFile()
    const after=await handle.stat()
    check(contents.length===stat.size && stat.size===after.size && stat.mtimeMs===after.mtimeMs,tr('文件正在更新，请重试', 'The file is being updated. Try again.'))
    return normalize(parseImportedJSON(contents))
  } finally { await handle.close() }
}

export function dayOf(timeZone) {
  const clock=new Intl.DateTimeFormat('en-CA',{timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
  return e=>clock.format(Date.parse(e.at))
}
export function select(data,options={}) {
  const {from,until,project,model,session,excludeProject,agent}=options
  checkAgent(agent)
  for(const field of [project,model,session,excludeProject,options.tool]) {
    if(field!==undefined) check(typeof field==='string'&&!!field.trim(),tr('筛选条件不能为空', 'Filters can’t be empty.'))
  }
  const tool=options.tool?toolID(options.tool):null
  const day=dayOf(options.timeZone)
  for (const bound of [from,until]) if(bound!=null)
    check(/^\d{4}-\d\d-\d\d$/.test(bound) && Number.isFinite(instant(bound+'T00:00:00Z')),tr('日期格式应为 YYYY-MM-DD', 'Use YYYY-MM-DD for dates.'))
  check(!from || !until || from<until,tr('结束日期须晚于开始日期', 'The end date must be later than the start date.'))
  return normalize(data).events.filter(e=>(!tool||tool===e.tool) && (!project||e.project===project) &&
    (!agent||agentRole(e)===agent) &&
    (!excludeProject||excludeProject!==e.project) && (!model||e.model===model) && (!session||e.session===session) &&
    (!from||day(e)>=from) && (!until||day(e)<until))
}
function empty() {return {total:0,input:0,cacheRead:0,cacheWrite:0,output:0,unclassified:0,count:0}}
function add(out,e,net) {
  const total=net ? (e.cacheRead==null?null:e.total-e.cacheRead) : e.total
  // Keep the subtotal separately once any record has an unknown net amount.
  // A measured zero is still a known record.
  if(total==null) {
    if(out.total!=null && out.count) {
      out.knownTotal=out.total
      out.knownCount=out.count
    }
    out.total=null
  } else if(out.total==null) {
    out.knownTotal=number((out.knownTotal??0)+total)
    out.knownCount=(out.knownCount??0)+1
  } else out.total=number(out.total+total)
  if(e.selected) out.selectedOnlyCount=(out.selectedOnlyCount??0)+1
  if(e.archiveTime) out.archiveTimeCount=(out.archiveTimeCount??0)+1
  if(e.cumulative) out.cumulativeCount=(out.cumulativeCount??0)+1
  for (const k of [...parts,'unclassified']) {
    const value=e[k]
    out[k]=value==null || out[k]==null ? null : number(out[k]+value)
  }
  out.count++
}
// Keep the model name intact, even when it contains punctuation used by
// human-readable reports. A missing model is not the string "null".
export function modelAgentGroups(events,role) {
  const groups=new Map()
  for(let i=0;i<events.length;i++) {
    const name=events[i].model,agent=role(events[i],i)
    const key=JSON.stringify([name,agent])
    if(!groups.has(key)) groups.set(key,{name,agent,indexes:[]})
    groups.get(key).indexes.push(i)
  }
  return [...groups.values()].sort((a,b)=>String(a.name).localeCompare(String(b.name))||a.agent.localeCompare(b.agent))
}
function modelAgents(events,net) {
  return modelAgentGroups(events,agentRole).map(({name,agent,indexes})=>{
    const group={name,agent,...empty()}
    for(const i of indexes) add(group,events[i],net)
    return group
  })
}
export function report(snapshot,options={}) {
  const data=normalize(snapshot)
  const {net=data.net,now=Date.now(),tool:filter,...scope}=options
  const tool=filter?toolID(filter):null
  const rows=select(data,options)
  const summary=empty()
  for(const e of rows) add(summary,e,net)
  summary.calls=rows.length&&rows.every(e=>typeof e.call==='boolean')?rows.filter(e=>e.call).length:null
  const sources=data.sources.filter(s=>includesSource(s,options))
  const tools=group(e=>e.tool)
  if(!rows.length && (options.agent || !sources.length || sources.some(s=>!['ok','empty'].includes(s.status)))) {
    for(const key of ['total',...parts,'unclassified']) summary[key]=null
  }
  function group(key, chronological=false) {
    const map=new Map()
    for(const e of rows) {
      const name=key(e)
      if(!map.has(name)) map.set(name,{name,...empty()})
      add(map.get(name),e,net)
    }
    return [...map.values()].sort((a,b)=>chronological?a.name.localeCompare(b.name):
      (b.total??-1)-(a.total??-1) || String(a.name).localeCompare(String(b.name)))
  }
  return {summary,net,restricted:data.restricted||!!options.agent,duplicates:options.agent?null:data.duplicates,
    projects:group(e=>e.project),models:group(e=>e.model),agents:group(agentRole),
    ...(options.byAgent===true?{modelAgents:modelAgents(rows,net)}:{}),
    sessions:group(e=>e.session),tools,days:group(dayOf(options.timeZone),true),
    sources:options.agent?sources.map(s=>({...s,count:tools.find(t=>t.name===s.tool)?.count??0})):sources,
    quotas:data.restricted||scoped(scope)||scope.previousFrom!=null||scope.previousUntil!=null
      ? [] : currentQuotas(snapshotQuotas.get(data),tool,now)}
}
