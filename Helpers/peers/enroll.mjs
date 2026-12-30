// One local setup request per process. No reader, listener or persistent grant.
import {randomUUID} from 'node:crypto'
import {closeSync,constants,fstatSync,fsyncSync,linkSync,lstatSync,mkdirSync,
  openSync,readFileSync,realpathSync,rmdirSync,unlinkSync,writeFileSync} from 'node:fs'
import {basename,dirname,isAbsolute,join,normalize,parse} from 'node:path'

const stat = path => lstatSync(path,{bigint:true})
const identity = s => [s.dev,s.ino,s.birthtimeNs].join(':')
const version = s => [identity(s),s.ctimeNs,s.mtimeNs,s.size].join(':')
function requireState(ok,state='invalid') {
  if (!ok) throw state
}
function privateItem(s) {
  requireState(s.uid===BigInt(process.getuid()) && !(s.mode & 0o077n),'permissions')
}
function pathName(path) {
  return typeof path==='string' && isAbsolute(path) && normalize(path)===path &&
    !/[\p{Cc}\p{Cf}]/u.test(path) && !path.endsWith('/')
}

// The system /var and /tmp aliases on macOS are common in URLs from AppKit.
// Do not accept user-created links, including links above the selected parent.
function directory(path,privateParent=false) {
  let part=parse(path).root
  for (const name of path.split('/').filter(Boolean)) {
    part=join(part,name)
    const s=stat(part)
    if (s.isSymbolicLink() && process.platform==='darwin' && ['/tmp','/var','/etc'].includes(part) &&
        realpathSync.native(part)==='/private'+part) part='/private'+part
    else requireState(s.isDirectory())
  }
  const s=stat(part)
  requireState(s.isDirectory())
  if (privateParent) privateItem(s)
  return identity(s)
}
function absent(path) {
  try { stat(path) }
  catch (e) { if (e.code==='ENOENT') return; throw e }
  throw 'exists'
}
function invitation(path) {
  const s=stat(path)
  requireState(s.isFile() && s.nlink===1n)
  privateItem(s)
  return version(s)
}

async function request() {
  const [major,minor]=process.versions.node.split('.').map(Number)
  requireState(major>24 || major===24 && minor>=2,'runtime')
  requireState(typeof process.getuid==='function','runtime')
  const input=[]
  let size=0
  for await (const chunk of process.stdin) {
    size+=chunk.length
    requireState(size<=4096)
    input.push(chunk)
  }
  const args=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(input)))
  requireState(process.argv.length===2 && args && Object.keys(args).sort().join()==='action,folder,invitation')
  const {action,folder,invitation:file}=args
  const create=action==='create'
  requireState((create||action==='join') && pathName(folder) && pathName(file))
  const name=basename(folder)
  const extension=create ? /\.tpinvite$/i : /\.(?:tpinvite|key)$/i
  requireState(name.trim()===name && !/^[.]|[:\\]/.test(name) &&
    [...new Intl.Segmenter().segment(name)].length<=32 && extension.test(file))
  requireState(folder!==file && !file.startsWith(folder+'/') && !folder.startsWith(file+'/'))
  const {pair,openPairView}=await import('./ledger.mjs')
  const parent=dirname(folder), delivery=dirname(file)
  const home=directory(parent,true), target=directory(delivery)
  absent(folder)
  const original=create ? absent(file) : invitation(file)
  process.umask(0o077)
  process.chdir(parent)
  requireState(identity(stat('.'))===home,'unavailable')
  // mkdir, not a prior existence check, decides the winner of simultaneous requests.
  mkdirSync(name,{mode:0o700})
  const created=identity(stat(name))
  const guard=()=>{
    requireState(directory(parent,true)===home && directory(folder,true)===created &&
      directory(delivery)===target,'unavailable')
    if (!create) requireState(invitation(file)===original,'unavailable')
  }
  // Relative writes inside the new directory stay there even if a parent moves.
  // Rollback only removes individually identified entries. Never walk or empty
  // a replacement directory, and never touch an invitation supplied for joining.
  const rollback=[]
  function track(path,id,dir=false) {
    const remove=()=>{
      const s=stat(path)
      requireState(identity(s)===id && (dir?s.isDirectory():s.isFile()&&s.nlink===1n),'unavailable')
      if (dir) rmdirSync(path)
      else unlinkSync(path)
    }
    rollback.push(remove)
    return remove
  }
  track(folder,created,true)
  try {
    process.chdir(name)
    guard()
    requireState(identity(stat('.'))===created,'unavailable')
    const stage='.setup-'+randomUUID(), ledger=join(stage,'peer.sqlite'), out=join(stage,'new.tpinvite')
    pair(create ? {state:stage,out} : {state:stage,key:file})
    const stageId=directory(stage,true), dbId=identity(stat(ledger))
    const removeStage=track(stage,stageId,true)
    track(ledger,dbId)
    const staged=create && invitation(out)
    const removeOutput=create && track(out,identity(stat(out)))
    guard()
    // Both are on the same volume. An exclusive link publishes the completed
    // ledger without rename's replace-existing behavior.
    linkSync(ledger,'peer.sqlite')
    requireState(directory(stage,true)===stageId && identity(stat(ledger))===dbId &&
      identity(stat('peer.sqlite'))===dbId && stat(ledger).nlink===2n,'unavailable')
    unlinkSync(ledger)
    track('peer.sqlite',dbId)
    const view=openPairView(folder)
    const role=create?'server':'client'
    requireState(view.identity && view.status().role===role,'unavailable')
    let published
    if (create) {
      const source=openSync(out,constants.O_RDONLY|constants.O_NONBLOCK|constants.O_NOFOLLOW)
      let bytes
      try {
        const s=fstatSync(source,{bigint:true})
        requireState(version(s)===staged && s.size<=128n,'unavailable')
        bytes=readFileSync(source)
      } finally { closeSync(source) }
      try {
        guard()
        requireState(invitation(out)===staged,'unavailable')
        const fd=openSync(file,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600)
        try {
          const s=fstatSync(fd,{bigint:true})
          track(file,identity(s))
          privateItem(s)
          requireState(s.nlink===1n && s.isFile(),'permissions')
          guard()
          requireState(invitation(file)===version(s),'unavailable')
          writeFileSync(fd,bytes)
          fsyncSync(fd)
          published=version(fstatSync(fd,{bigint:true}))
        } finally { closeSync(fd) }
      } finally { bytes.fill(0) }
      removeOutput()
    }
    removeStage()
    guard()
    requireState((!create || invitation(file)===published) && view.status().role===role,'unavailable')
    return {state:'paired',identity:view.identity,role}
  } catch (error) {
    for (const remove of rollback.reverse()) try { remove() } catch {}
    throw error
  }
}

function failure(error) {
  if (['exists','invalid','permissions','runtime','unavailable'].includes(error)) return error
  if (error?.code==='EEXIST') return 'exists'
  if (['EACCES','EPERM','EROFS'].includes(error?.code)) return 'permissions'
  if (error instanceof SyntaxError || error?.reason==='pairing' ||
      ['ENOENT','ELOOP','ENOTDIR','ERR_ENCODING_INVALID_ENCODED_DATA'].includes(error?.code)) return 'invalid'
  return 'unavailable'
}
process.stdout.write(JSON.stringify(await request().catch(error=>({state:failure(error)}))))
