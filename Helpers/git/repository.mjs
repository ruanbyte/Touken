import { t as tr, UserError } from '../language.mjs'
import {spawnSync} from 'node:child_process'
import {closeSync,constants,fstatSync,lstatSync,openSync,readSync,realpathSync} from 'node:fs'
import {devNull} from 'node:os'
import {basename,dirname,join,relative,resolve} from 'node:path'
import {branchName,gitLocation,objectID} from './evidence.mjs'

const executable='/usr/bin/git'
const env={LC_ALL:'C',GIT_CONFIG_NOSYSTEM:'1',GIT_CONFIG_GLOBAL:devNull,GIT_TERMINAL_PROMPT:'0',
  GIT_ALLOW_PROTOCOL:'',GIT_GRAFT_FILE:devNull}
const flags=['--git-dir=.git','--work-tree=.','--no-pager','--no-lazy-fetch','--no-optional-locks',
  '--no-replace-objects','-c','core.hooksPath='+devNull,'-c','core.fsmonitor=false']
const fail=()=>{ throw new UserError(tr('无法只读核对仓库，请检查本机 Git 版本、工作目录和历史是否完整', 'Couldn’t inspect this repository. Check your Git version, working folder and local history.')) }

// These three administrative files are pointers, not paths we can trust.
// Open only files under explicitly supplied roots. No directory from a log
// or unverified gitfile ever becomes a subprocess cwd or a file to follow.
function pointer(file,prefix='') {
  const before=lstatSync(file)
  if (!before.isFile() || before.nlink!==1 || before.size>8192) fail()
  const fd=openSync(file,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
  try {
    const stat=fstatSync(fd)
    if (!stat.isFile() || stat.ino!==before.ino || stat.dev!==before.dev || stat.size!==before.size) fail()
    const bytes=Buffer.alloc(stat.size+1)
    if (readSync(fd,bytes,0,bytes.length,0)!==stat.size) fail()
    const value=new TextDecoder('utf-8',{fatal:true}).decode(bytes.subarray(0,stat.size)).replace(/\r?\n$/,'')
    if (!value.startsWith(prefix) || /[\p{Cc}\p{Cf}]/u.test(value)) fail()
    const path=value.slice(prefix.length)
    if (!path || /^[\\/]{2}|:\/\//.test(path)) fail()
    const base=dirname(file), target=resolve(base,path)
    const written=path
    // Reject interior '..' segments that would silently collapse a symlink.
    if (written!==target && written!==relative(base,target)) fail()
    return target
  } finally { closeSync(fd) }
}

function locationsFor(root,location,worktrees) {
  const locations=new Map([[location,'primary']])
  if (!Array.isArray(worktrees) || worktrees.length>32) throw new UserError(tr('最多指定 32 个附加工作树', 'Specify up to 32 additional worktrees.'))
  if (!worktrees.length) return locations
  try {
    const common=join(realpathSync(root),'.git'), registry=join(common,'worktrees')
    if (!lstatSync(registry).isDirectory()) fail()
    const used=new Set()
    for (const path of worktrees) {
      if (typeof path!=='string' || !path.trim() || /^[\\/]{2}|:\/\//.test(path)) fail()
      const dir=resolve(path), key=gitLocation(dir)
      if (!key || locations.has(key) || !lstatSync(dir).isDirectory()) fail()
      const tree=realpathSync(dir)
      if (used.has(tree)) fail()
      used.add(tree)
      const file=join(tree,'.git'), target=pointer(file,'gitdir: ')
      if (dirname(target)!==registry) fail()
      const admin=join(registry,basename(target))
      if (!lstatSync(admin).isDirectory() || !lstatSync(join(admin,'HEAD')).isFile() ||
          pointer(join(admin,'commondir'))!==common ||
          pointer(join(admin,'gitdir'))!==file) fail()
      locations.set(key,String(locations.size))
    }
  } catch { throw new UserError(tr('请核对 --worktree。只支持属于所选主库、连接完整且未重复的本机附加工作树', 'Check --worktree. Each folder must be a distinct, connected local worktree of the selected repository.')) }
  return locations
}

// Only compare local, direct refs/pull/<number>/head tips with the exact
// recorded output. A merge preview, branch name or ancestor is insufficient.
function localPulls(run) {
  const heads=new Map()
  const rows=run(['for-each-ref','--count=10001','--format=%(objectname) %(refname) %(symref)|','refs/pull/*/head'])
  const lines=rows ? rows.split('\n') : []
  if (lines.length>10000) throw new UserError(tr('本机 PR 引用超过一万条，请省略 --pull-refs 后核对其他维度', 'More than 10,000 local PR references. Omit --pull-refs to inspect the other breakdowns.'))
  let count=0
  for (const line of lines) {
    const match=/^([a-f0-9]+) refs\/pull\/([1-9]\d{0,14})\/head \|$/.exec(line)
    if (!match || !objectID(match[1])) continue
    const id=match[1]
    if (!heads.has(id)) heads.set(id,[])
    heads.get(id).push(Number(match[2]))
    count++
  }
  for (const numbers of heads.values()) numbers.sort((a,b)=>a-b)
  return {heads,count}
}

export function repository(repo,base,{worktrees=[],pullRefs=false}={}) {
  if (typeof repo!=='string' || !repo.trim() || /^[\\/]{2}|:\/\//.test(repo))
    throw new UserError(tr('请用 --repo 明确指定一个本机 Git 工作目录', 'Use --repo to choose a local Git working directory.'))
  if (base!==undefined && !branchName(base)) throw new UserError(tr('请指定有效的本地基准分支名', 'Enter a valid local base branch name.'))
  const root=resolve(repo), location=gitLocation(root)
  // Do not walk up to an enclosing repo or follow a gitfile into a different
  // worktree. Reject redirections through Git's shared object directories.
  const stat=file=>lstatSync(join(root,'.git',file),{throwIfNoEntry:false})
  try {
    if (!location || !lstatSync(root).isDirectory() ||
        !['','objects','refs'].every(k=>stat(k)?.isDirectory()) ||
        ['config','HEAD','objects/info','objects/pack','refs/heads','packed-refs','refs/pull'].some(k=>stat(k)?.isSymbolicLink()) ||
        ['commondir','objects/info/alternates','objects/info/http-alternates'].some(stat)) fail()
  } catch { throw new UserError(tr('请选择本机普通 Git 工作目录的根目录，暂不支持链接或共享对象库', 'Select the root of a local Git working directory. Linked folders and shared object stores aren’t supported.')) }

  const locations=locationsFor(root,location,worktrees)
  function run(args,input='') {
    const result=spawnSync(executable,[...flags,...args],{cwd:root,env,input,encoding:'utf8',
      stdio:['pipe','pipe','ignore'],timeout:8000,maxBuffer:24*1024*1024,windowsHide:true})
    if (result.status!==0 || result.error) fail()
    return result.stdout.trim()
  }
  const shallow=run(['rev-parse','--is-shallow-repository'])
  if (!['true','false'].includes(shallow)) fail()
  const tip=base && run(['rev-parse','--verify','--end-of-options','refs/heads/'+base+'^{commit}'])
  if (base && !objectID(tip)) fail()

  const pulls=pullRefs ? localPulls(run) : null
  return {locations,pulls,check(events) {
    const ids=new Set(), starts=new Set()
    let linked=false
    for (const e of events) {
      if (e.gitEvidence!=='event' || !locations.has(e.gitLocation)) continue
      for (const id of [e.gitCommit,e.gitOutput,e.gitAmendedBy,e.gitRevertedBy]) if (objectID(id)) ids.add(id)
      if (e.gitOutput) linked=true
      if (e.gitAmendedBy) starts.add(e.gitOutput).add(e.gitAmendedBy)
      if (e.gitRevertedBy) starts.add(e.gitRevertedBy)
    }
    const commits=new Set()
    if (ids.size>200000) throw new UserError(tr('提交记录过多，请缩小日期或项目范围', 'Too many commits. Narrow the dates or project scope.'))
    if (ids.size) {
      const lines=run(['cat-file','--batch-check=%(objectname) %(objecttype)'],[...ids].join('\n')+'\n')
      for (const line of lines.split('\n')) {
        const [id,type]=line.split(' ')
        if (type==='commit' && ids.has(id)) commits.add(id)
      }
    }
    const parents=new Map(), roots=[...starts].filter(id=>commits.has(id))
    if (tip && linked && commits.size) roots.push(tip)
    // Keep history reads bounded. A truncated graph can prove reachability,
    // but cannot prove absence. No commit bodies, authors or dates are read out.
    if (roots.length) {
      const graph=run(['rev-list','--parents','--max-count=100000','--stdin'],roots.join('\n')+'\n')
      for (const line of graph.split('\n')) {
        const [id,...links]=line.split(' ')
        if (!objectID(id) || !links.every(objectID)) fail()
        parents.set(id,links)
      }
    }
    const partial=parents.size===100000 || shallow==='true'
    // Bound the total work even for a snapshot with many different revert pairs.
    let budget=1_000_000
    function ancestors(from,goal) {
      const seen=new Set(), stack=[from]
      while (stack.length) {
        const id=stack.pop()
        if (seen.has(id)) continue
        if (goal && --budget<0) break
        seen.add(id)
        if (id===goal) break
        for (const parent of parents.get(id)??[]) stack.push(parent)
      }
      return seen
    }
    const onBase=tip && ancestors(tip), reverts=new Map()
    function verifiedRevert(revert,id) {
      const key=revert+':'+id
      if (!reverts.has(key)) reverts.set(key,ancestors(revert,id).has(id))
      return reverts.get(key)
    }
    return {commits,partial,output(e) {
      const {gitOutput:id,gitAmendedBy:amend,gitRevertedBy:revert}=e
      if (!id || !commits.has(id)) return {name:null,state:id?'unverified':'unknown'}
      const state=!tip?'committed':onBase.has(id)?'merged':partial?'committed':'pending'
      const result={name:id,state}
      // The provider must explicitly identify the relationship. A sibling
      // commit or a later descendant alone is insufficient.
      if (amend || revert) {
        result.change='unverified'
        if (amend && !revert && amend!==id && parents.has(id) && parents.has(amend) &&
            !partial && parents.get(amend).join()===parents.get(id).join())
          Object.assign(result,{change:'amended',related:amend})
        if (revert && !amend && revert!==id && parents.has(revert) && verifiedRevert(revert,id))
          Object.assign(result,{change:'reverted',related:revert})
      }
      return result
    }}
  }}
}
