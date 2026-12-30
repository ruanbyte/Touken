import { t as tr, unit, formatLocale, UserError } from '../language.mjs'
import {parseArgs} from 'node:util'
import {loadSnapshot,normalize,report,select} from '../report.mjs'
import {repository} from './repository.mjs'

const states={unknown:tr('没有产出关联', 'No linked output'),unverified:tr('提交未核实', 'Commit unverified'),committed:tr('已核实本地提交', 'Local commit verified'),
  merged:tr('在基准分支历史中', 'In base branch history'),pending:tr('尚未进入基准分支历史', 'Outside base branch history')}
const changes={amended:tr('记录注明已修订', 'Marked as amended'),reverted:tr('记录注明已撤销', 'Marked as reverted'),unverified:tr('变更关系未核实', 'Change link unverified')}
const amount=n=>n==null?'—':n.toLocaleString(formatLocale())


function sum(previous,value) {
  if (previous==null || value==null) return null
  if (!Number.isSafeInteger(previous+value)) throw new UserError(tr('用量数字超出范围', 'Usage is out of range.'))
  return previous+value
}
function add(map,fields,total) {
  const key=JSON.stringify(fields)
  if (!map.has(key)) map.set(key,{...fields,count:0,total:0})
  const row=map.get(key)
  row.count++
  row.total=sum(row.total,total)
  return row
}
const sorted=map=>[...map.values()].sort((a,b)=>(b.total??-1)-(a.total??-1))

// A session can contribute to several branches. Count distinct sessions
// inside each slice and independently for the whole tree, without returning
// session identifiers. Do not turn auxiliary accounting entries into calls.
function observe(group,row) {
  if (!group.sessions) {
    group.sessions=new Set()
    group.withoutSession=0
    group.calls=0
  }
  if (row.session) group.sessions.add(row.tool+':'+row.session)
  else group.withoutSession++
  if (typeof row.call!=='boolean') group.calls=null
  else if (group.calls!==null && row.call) group.calls++
}

// Charges use the selected basis, but individual components always describe
// the original counts, including cache reads even in net mode.
function detail(group,row) {
  if (group.count===1) {
    group.first=group.last=row.at
    group.input=group.cacheRead=group.cacheWrite=group.output=0
  }
  if (row.at<group.first) group.first=row.at
  if (row.at>group.last) group.last=row.at
  for (const key of ['input','cacheRead','cacheWrite','output']) group[key]=sum(group[key],row[key])
}

export function gitReport(snapshot,{repo,base,worktrees,pullRefs,details=false,...filters}={}) {
  const data=normalize(snapshot), rows=select(data,filters)
  const {summary,net,sources,duplicates}=report(data,filters)
  const local=repository(repo,base,{worktrees,pullRefs})
  const history=local.check(rows)
  const branches=new Map(), commits=new Map(), outputs=new Map(), trees=new Map()
  let sessionOnly=0, otherLocation=0
  for (const row of rows) {
    const total=net ? (row.cacheRead==null ? null : row.total-row.cacheRead) : row.total
    const here=local.locations.has(row.gitLocation)
    if (row.gitLocation && !here) otherLocation++
    else if (here && row.gitEvidence==='session') sessionOnly++
    const e=here && row.gitEvidence==='event' ? row : {}
    const tree=add(trees,{name:local.locations.get(e.gitLocation)??null},total)
    observe(tree,row)
    const slice=add(tree.branches??=new Map(),{name:e.gitBranch??null},total)
    observe(slice,row)
    const branch=add(branches,{name:e.gitBranch??null},total)
    if (details) {
      observe(branch,row)
      detail(branch,row)
      detail(slice,row)
    }
    add(commits,{name:history.commits.has(e.gitCommit) ? e.gitCommit : null},total)
    add(outputs,history.output(e),total)
  }
  if (details) for (const branch of branches.values()) branch.sessions=branch.sessions.size
  for (const tree of trees.values()) {
    tree.sessions=tree.sessions.size
    tree.branches=sorted(tree.branches)
    for (const branch of tree.branches) branch.sessions=branch.sessions.size
  }
  let pullCount=0
  if (local.pulls) for (const row of outputs.values()) {
    const numbers=local.pulls.heads.get(row.name)
    if (numbers) {
      pullCount+=numbers.length
      if (pullCount>100000) throw new UserError(tr('PR 关联过多，请缩小日期范围或省略 --pull-refs', 'Too many PR links. Narrow the date range or omit --pull-refs.'))
      row.pullHeads=numbers
    }
  }
  return {summary,net,duplicates,base:base??null,sessionOnly,otherLocation,
    worktrees:sorted(trees),...(local.pulls ? {pullRefs:local.pulls.count} : {}),
    incomplete:sources.some(s=>!['ok','empty'].includes(s.status)),partialHistory:history.partial,
    branches:sorted(branches),commits:sorted(commits),outputs:sorted(outputs)}
}
