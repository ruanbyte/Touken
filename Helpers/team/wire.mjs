import { t as tr } from '../language.mjs'
import {createHash,createHmac} from 'node:crypto'
import {lstat} from 'node:fs/promises'
import {homedir} from 'node:os'
import {loadSnapshot,names,normalize} from '../report.mjs'
import {check,request,responseObject} from './oidc.mjs'

export const hash=value=>createHash('sha256').update(JSON.stringify(value)).digest('hex')
export const day=ms=>new Date(ms).toISOString().slice(0,10)
const midnight=d=>Date.parse(d+'T00:00:00Z')
const valid=d=>/^\d{4}-\d{2}-\d{2}$/.test(d) && Number.isFinite(midnight(d)) && day(midnight(d))===d

// The same list constructs the exact preview and the outbound JSON. Metadata
// and identifiers from individual rows never enter the aggregate or its keys.
const fields={total:'ai.total_tokens',input:'ai.input_tokens',output:'ai.output_tokens',
  cacheRead:'ai.cache_read_tokens',cacheWrite:'ai.cache_write_tokens',unclassified:'ai.unclassified_tokens',count:'ai.record_count',call:'ai.call_count'}
export const allowedNumbers=Object.freeze(Object.values(fields))

export function windowFor({from,until,every,resend=false},now=Date.now()) {
  const today=day(now)
  if (every!==undefined)
    check(!until && !resend && Number.isInteger(every) && every>=5 && every<=1440,tr('定时间隔为 5 至 1440 分钟，不支持重发或指定结束日', 'Choose a 5–1,440 minute interval. Scheduled sync can’t resend or use a fixed end date.'),'dates')
  if (resend) check(from && until,tr('重发必须明确指定起止日期', 'Specify both dates when resending.'),'dates')
  until??=today
  check(valid(until) && until<=today,tr('结束日不含当天，最迟为今天（UTC）', 'The end date is excluded and can be no later than today in UTC.'),'dates')
  from??=day(midnight(until)-7*86400000)
  check(valid(from) && from<until && from>=day(midnight(today)-180*86400000),tr('请选最近 180 个完整 UTC 日内的有效范围', 'Choose dates within the last 180 full UTC days.'),'dates')
  return {from,until,every:every??null,resend}
}

async function snapshot(file) {
  const before=await lstat(file)
  check(before.isFile(),tr('请选择本机的常规用量快照', 'Select a regular local usage snapshot.'),'source')
  const data=await loadSnapshot(file)
  const after=await lstat(file)
  check(['dev','ino','mtimeMs','ctimeMs','size'].every(k=>before[k]===after[k]),tr('快照正在更新，请重试', 'The snapshot is being updated. Try again.'),'source')
  return data
}

export async function summary(file,range,native=false,selection) {
  let data
  if (native && file===null) {
    check(Array.isArray(selection) && selection.length && new Set(selection).size===selection.length &&
      selection.every(tool=>typeof tool==='string' && Object.hasOwn(names,tool)),tr('请明确选择要读取的工具', 'Choose the tools to read.'),'source')
    const {scanSnapshot}=await import('../readers/index.mjs')
    data=normalize(await scanSnapshot({home:homedir(),tools:selection,usageOnly:true}))
  } else data=await snapshot(file)
  const {events,sources}=data
  if (native) {
    check(!data.restricted,tr('请选择完整的本机快照，不支持筛选后的导出', 'Choose a complete local snapshot. Filtered exports aren’t supported.'),'source')
    const counts=new Map(sources.map(s=>[s.tool,0]))
    check(counts.size===sources.length,tr('快照来源重复，请重新读取', 'Duplicate sources in this snapshot. Read the sources again.'),'source')
    for (const event of events) counts.set(event.tool,(counts.get(event.tool)??0)+1)
    check(counts.size===sources.length && sources.every(s=>s.count===counts.get(s.tool) &&
      (!s.count || s.status==='ok' || s.status==='partial'),'source'),tr('快照中的记录与来源不符，请重新读取', 'Records and sources disagree. Read the sources again.'),'source')
  }
  const tools=[...new Set([...sources.map(s=>s.tool),...events.map(e=>e.tool)])].sort()
  check(tools.length,tr('请先选择有效的本机快照，不能使用双机汇总', 'Choose a local snapshot instead of a combined device summary.'),'source')
  const incompleteTools=sources.filter(s=>!['ok','empty'].includes(s.status)).map(s=>s.tool).sort()
  const incomplete=incompleteTools.length>0
  const rows=new Map()
  for (const event of events) {
    const date=event.at.slice(0,10)
    if (date<range.from || date>=range.until) continue
    if (!rows.has(date)) rows.set(date,{})
    const row=rows.get(date)
    for (const [key,name] of Object.entries(fields)) {
      const v=key==='count'?1:key==='call'?(typeof event.call==='boolean'?Number(event.call):null):event[key]
      if (v===null || row[name]===null) {
        row[name]=null
        continue
      }
      const sum=(row[name]??0)+v
      check(Number.isSafeInteger(sum) && sum>=0,tr('当日用量数字无效', 'Invalid usage for this date.'),'source')
      row[name]=sum
    }
  }
  const days=[...rows.keys()].sort().map(date=>{
    const numbers=Object.fromEntries(Object.entries(rows.get(date)).filter(([,v])=>v!==null))
    return {date,numbers}
  })
  return {tools,incomplete,days,...(native?{incompleteTools}:{})}
}

export function payload(rows,key) {
  const tag=text=>createHmac('sha256',key).update(text).digest('hex')
  const spans=rows.map(({date,numbers})=>{
    const start=BigInt(midnight(date))*1000000n
    return {traceId:tag('trace/'+date).slice(0,32),spanId:tag('span/'+date).slice(0,16),name:'token-preview/daily',
      startTimeUnixNano:String(start),endTimeUnixNano:String(start+1000000n),
      attributes:allowedNumbers.filter(k=>numbers[k]!==undefined).map(key=>{
        check(Number.isSafeInteger(numbers[key]) && numbers[key]>=0)
        return {key,value:{intValue:String(numbers[key])}}
      })}
  })
  return {resourceSpans:[{resource:{attributes:[{key:'codeburn.device_id',value:{stringValue:tag('device').slice(0,16)}}]},
    scopeSpans:[{spans}]}]}
}

// A transport failure, malformed receipt, partial success or unexpected HTTP
// response proves nothing about acceptance. Never convert it to a safe retry.
export async function post(url,body,bearer,signal) {
  const response=await request(url,signal,{method:'POST',headers:{'Content-Type':'application/json',
    Authorization:'Bearer '+bearer},body:JSON.stringify(body)})
  if ([400,401,403,413,415,429].includes(response.status)) {
    const header=response.headers.get('retry-after')??''
    const after=/^\d+$/.test(header) ? Date.now()+Number(header)*1000 : Date.parse(header)
    await response.body?.cancel()
    return {rejected:response.status,retryAt:response.status===429?Math.max(
      Date.now()+5000,Number.isSafeInteger(after) && after<=8640000000000000?after:0):null}
  }
  const result=await responseObject(response)
  check(Object.keys(result).every(k=>k==='partialSuccess'))
  if (Object.hasOwn(result,'partialSuccess')) {
    const p=result.partialSuccess
    check(p && typeof p==='object' && !Array.isArray(p) && Object.keys(p).every(k=>['rejectedSpans','errorMessage'].includes(k)) &&
      (!Object.hasOwn(p,'rejectedSpans') || [0,'0'].includes(p.rejectedSpans)) && (!Object.hasOwn(p,'errorMessage') || typeof p.errorMessage==='string'))
  }
  return {rejected:null,retryAt:null}
}
