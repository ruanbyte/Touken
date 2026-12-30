// Shared by setup, protection and project defaults. An older, unmarked lock
// or an owner on another machine is never assumed to be stale.
import { createHash, randomUUID } from 'node:crypto'
import { lstatSync, mkdirSync, readdirSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs'
import { hostname } from 'node:os'
import { join } from 'node:path'

const device = createHash('sha256').update(hostname()).digest('hex').slice(0,24)
const lock = root => join(root,'claude-settings.busy')
const stat = file => lstatSync(file,{throwIfNoEntry:false})
const owned = entry =>
  entry.uid === process.getuid() && !(entry.mode & 0o077)

function inspect(path) {
  try {
    const dir = stat(path)
    if (!dir) return {busy:false}
    if (!dir.isDirectory() || !owned(dir)) return {busy:true}
    const names = readdirSync(path)
    const match = names.length === 1 && /^([0-9a-f]{24})-([1-9]\d{0,9})-([0-9a-f-]{36})$/.exec(names[0])
    if (!match || match[1] !== device || Number(match[2]) > 2147483647) return {busy:true}
    const marker = join(path,names[0]), file = stat(marker)
    if (file?.isFile() && file.size === 0 && file.nlink === 1 && owned(file)) {
      try { process.kill(Number(match[2]),0) }
      catch (e) { if (e.code === 'ESRCH') return {busy:false,marker} }
    }
  } catch { /* Missing information must not unlock another writer. */ }
  return {busy:true}
}

export const settingsBusy = root => inspect(lock(root)).busy
export function acquireSettings(root) {
  const path = lock(root), previous = inspect(path)
  if (previous.busy) return null
  const owner = join(path,device + '-' + process.pid + '-' + randomUUID())
  const release = marker => {
    // Only the contender that unlinked this exact random name can rmdir.
    unlinkSync(marker)
    rmdirSync(path)
  }
  try {
    if (previous.marker) release(previous.marker)
    mkdirSync(path,{mode:0o700})
    try { writeFileSync(owner,'',{flag:'wx',mode:0o600}) }
    catch (e) { rmdirSync(path); throw e }
  } catch { return null }
  return () => release(owner)
}
