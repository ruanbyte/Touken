import {isAbsolute,resolve} from 'node:path'
import {digest} from '../readers/core.mjs'

// Never visit a path from a log. Match only a fingerprint of the exact directory.
export function localDirectory(cwd) {
  return typeof cwd==='string' && isAbsolute(cwd) && cwd.length<=4096 &&
    !/[\p{Cc}\p{Cf}]|^[\\/]{2}|(?:^|[\\/])\.\.(?:[\\/]|$)/u.test(cwd)
}
export function gitLocation(cwd) {
  return localDirectory(cwd) ? digest('git-location/v1',resolve(cwd)) : null
}

export const objectID = s => typeof s==='string' && /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(s) && !/^0+$/.test(s)

// Branch metadata is untrusted. Accept simple labels and common branch prefixes,
// never arbitrary nested paths, ref expressions, shell text or remote names.
export function branchName(value) {
  return typeof value==='string' && value.length<=100 && !value.includes('..') &&
    !/(?:\.|\.lock)$|^(?:HEAD|unknown|null|undefined|detached)$/i.test(value) &&
    /^(?:(?:feat|feature|fix|bugfix|hotfix|release|chore|refactor|docs|test|dev|codex|claude)\/)?[\p{L}\p{N}_][\p{L}\p{N}_-]*(?:\.[0-9]+)*$/u.test(value)
}

export function gitFields(row) {
  const {gitEvidence,gitLocation,gitBranch,gitCommit,gitOutput,gitRevertedBy,gitAmendedBy}=row
  if (!['event','session'].includes(gitEvidence) ||
      typeof gitLocation!=='string' || !/^[a-f0-9]{32}$/.test(gitLocation)) return {}
  const fields={gitEvidence,gitLocation}
  if (branchName(gitBranch)) fields.gitBranch=gitBranch
  if (objectID(gitCommit)) fields.gitCommit=gitCommit
  // A starting revision (including a session header) never proves authorship.
  if (gitEvidence==='event' && objectID(gitOutput)) {
    fields.gitOutput=gitOutput
    if (objectID(gitRevertedBy)) fields.gitRevertedBy=gitRevertedBy
    if (objectID(gitAmendedBy)) fields.gitAmendedBy=gitAmendedBy
  }
  // A turn may identify the worktree without a branch (e.g. detached HEAD).
  return gitEvidence==='event' || fields.gitBranch || fields.gitCommit ? fields : {}
}

const identifier=s=>typeof s==='string' && !!s.trim() && s.length<=512
function directCommit(block) {
  const command=block.input?.command
  // The operation is attached to a single Bash result. Only accept a direct
  // commit in the recorded cwd, not directory changes or compound commands.
  if (block.name!=='Bash' || typeof command!=='string' || command.length>4096 ||
      block.input.run_in_background || ['cwd','workdir','working_directory','env'].some(key=>key in block.input) ||
      !/^[ \t]*git[ \t]+commit(?:[ \t]|$)/.test(command) || /[;&|<>$\\\x60\r\n()]/.test(command)) return false
  // Listing modes (--short, --porcelain, -z, --dry-run) create no commit.
  // Keep an allowlist so abbreviated and future switches cannot slip through.
  return command.replace(/["']/g,'').trim().split(/[ \t]+/).slice(2).every(word=>!word.startsWith('-') ||
    /^(?:-[amqn]+|--(?:all|amend|allow-empty|no-edit|no-verify|message|quiet))$/.test(word))
}

function time(value) {
  return typeof value==='string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(value)
    ? Date.parse(value) : NaN
}

// Optional, only instantiated for scan --git. Never store tool arguments,
// tool results, plain identifiers or a path. Associate the commit with the
// exact usage row after source-level deduplication, not with the whole turn.
export class ClaudeCommits {
  calls=new Map()
  segment=0

  reset() { this.segment++ }

  capture(line,source) {
    const content=line.message?.content
    if (!this.calls || !Array.isArray(content) || !identifier(line.sessionId)) return
    const asking=line.type==='assistant' && line.message.role==='assistant'
    if (!asking && !(line.type==='user' && line.message.role==='user')) return
    const blocks=content.filter(b=>b?.type===(asking?'tool_use':'tool_result'))
    const location=gitLocation(line.cwd)
    for (const block of blocks) {
      const id=asking ? block.id : block.tool_use_id
      if (!identifier(id)) continue
      const key=digest('claude','git-call',line.sessionId,id)
      const call=this.calls.get(key)
      if (!call && this.calls.size>=200000) { this.calls=null; return }
      if (asking) {
        // Duplicate tool IDs leave the call ambiguous. Never let one
        // association replace another or an oversized log grow unbounded.
        if (call) { call.invalid=true; continue }
        const event=source.eventID(['message',line.message.id])
        if (line.isMeta || !location || blocks.length!==1 || !identifier(line.message.id) || !directCommit(block)) {
          this.calls.set(key,{event,invalid:true})
          continue
        }
        this.calls.set(key,{event,location,session:digest('claude','session',line.sessionId),
          segment:this.segment,at:time(line.timestamp)})
      } else if (!call) {
        this.calls.set(key,{invalid:true})
      } else if (!call.invalid) {
        const result=line.toolUseResult, sha=result?.gitOperation?.commit?.sha
        if (call.segment!==this.segment || call.location!==location || call.sha || blocks.length!==1 ||
            !(time(line.timestamp)>=call.at) ||
            line.isMeta || line.isCompactSummary || block.is_error || block.isError || !objectID(sha) ||
            result.interrupted || result.error || result.failed || result.is_error || result.isError ||
            result.success===false || ['failed','error','cancelled'].includes(result.status) ||
            (result.exitCode??0)!==0 || (result.exit_code??0)!==0)
          call.invalid=true
        else call.sha=sha
      }
    }
  }

  finish(source) {
    if (!this.calls) return
    const claims=new Map(), owners=new Set(), contested=new Set()
    for (const call of this.calls.values()) {
      if (!call.event) continue
      const {event,location,sha}=call, row=source.rows.get(event)
      if (call.invalid || !sha) { claims.set(event,null); continue }
      if (!row || row.gitEvidence!=='event' || row.gitLocation!==location || row.session!==call.session) continue
      if (claims.has(event)) claims.set(event,null)
      else claims.set(event,sha)
      if (sha && owners.has(sha)) contested.add(sha)
      if (sha) owners.add(sha)
    }
    for (const [event,sha] of claims) if (sha && !contested.has(sha)) source.rows.get(event).gitOutput=sha
  }
}
