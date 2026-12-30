// Input schemas adapted from CodeBurn (© 2026 AgentSeal, MIT, see CodeBurn-LICENSE.txt)
// and UsageCore. No message body, tool arguments, or request text enter the result.
import { count, date, delta, digest, disjoint, identifier, inclusive, measured, readJSON, requireValue } from './core.mjs';
import { TurnEvidence } from '../insights/capture.mjs';
import { ClaudeCommits,gitFields,gitLocation,localDirectory } from '../git/evidence.mjs';

const child = /^[^.]/;
const taskID = /^[\w-]{1,128}$/;

function codexUsage(u) {
  measured(u);
  return inclusive(u.input_tokens,u.cached_input_tokens,u.cache_write_input_tokens,
    u.output_tokens,u.total_tokens,u.reasoning_output_tokens);
}

const roleID = value => typeof value==='string' && value.trim() && Buffer.byteLength(value)<=256 && !/\p{Cc}/u.test(value);
const inferred = value => value?.archiveTime===true || value?.timestamp_source==='archive_page';

// Missing spawn metadata is not proof of an ordinary human session. Keep
// only a local comparison key until all copies of the header have agreed.
function roleEvidence(line,meta) {
  if (!roleID(meta.id) || inferred(line) || inferred(meta) ||
      meta.thread_id!=null && meta.thread_id!==meta.id ||
      ['id','thread_id','session_id'].some(key=>line[key]!=null && line[key]!==meta[key])) return null;
  if (meta.source==null || meta.source==='cli' || meta.source==='vscode') {
    if (meta.thread_source!=null || meta.subagent_history_start_ordinal!=null ||
        meta.parent_thread_id!=null || meta.forked_from_id!=null ||
        meta.session_id!=null && meta.session_id!==meta.id) return null;
    // A modern ancestor may have an explicit session ID but no declared
    // client. It can anchor a child without claiming its own role.
    return meta.source==null ? 'unmarked' : 'main';
  }
  const agent = meta.source?.subagent;
  const parent = agent?.thread_spawn?.parent_thread_id;
  if (!roleID(parent) || parent === meta.id || Object.keys(meta.source).length !== 1 ||
      Object.keys(agent).length !== 1 ||
      meta.thread_source != null && meta.thread_source !== 'subagent' ||
      [meta.forked_from_id,meta.parent_thread_id].some(id=>id != null && id !== parent) ||
      meta.session_id != null && !roleID(meta.session_id)) return null;
  return digest('spawn',parent,meta.session_id);
}

// Resolve all headers before classifying any worker. A session envelope
// may name the root rather than the immediate parent. Every ancestor must
// have a fully read modern response stream in every copy. The same 32-level
// bound as FolderScanner also rejects cycles.
function familyRoot(session,families,unverified) {
  let root;
  for(let depth=0;depth<32;depth++) {
    const node=families.get(session);
    if(!node || depth && unverified.has(session)) return null;
    if(node.envelope && root && node.envelope!==root) return null;
    root ??= node.envelope;
    if(!node.parent) return root && root!==session ? null : session;
    session=node.parent;
  }
  return null;
}

function roleMatches(line,p,session,envelope,worker) {
  if (!roleID(p.response_id) || inferred(line) || inferred(p) || inferred(p.usage) ||
      (worker || Object.hasOwn(p,'thread_id')) && p.thread_id!==session ||
      Object.hasOwn(p,'session_id') && p.session_id!==session && !(worker && envelope!=null && p.session_id===envelope) ||
      [p.turn_id,p.root_turn_id].some(value=>value!=null && !roleID(value))) return false;
  // A worker can legitimately share an ancestor's root turn.
  if (!worker && p.turn_id!=null && p.root_turn_id!=null && p.turn_id!==p.root_turn_id) return false;
  return corroboratedScope(line,p);
}

// Only the payload can identify its turn. A wrapper or measurement is
// allowed to corroborate that identity, never to replace or supply it.
const scopeKeys=['session_id','thread_id','turn_id','root_turn_id','response_id']
function consistentScope(line,p,session,activeTurn) {
  if(!p || ['session_id','thread_id'].some(key=>Object.hasOwn(p,key) && p[key]!==session)) return false
  for(const id of [p.turn_id,p.root_turn_id]) {
    if(id!=null && (typeof id!=='string'||!id.trim()||Buffer.byteLength(id)>256)) return false
  }
  if(p.root_turn_id!=null && p.root_turn_id!==(p.turn_id??activeTurn)) return false
  return corroboratedScope(line,p)
}
function corroboratedScope(line,p) {
  for(const nested of [line,p.turn_attribution,p.usage,p.info,p.info?.last_token_usage,p.info?.total_token_usage]) {
    if(nested==null) continue
    if(typeof nested!=='object'||Array.isArray(nested)) return false
    for(const key of scopeKeys) if(nested[key]!=null &&
      (typeof p[key]!=='string'||nested[key]!==p[key])) return false
  }
  return true
}

export async function codex(source) {
  const turns = source.usageOnly ? null : new TurnEvidence(source);
  const agents = new Map();
  const disputed = new Set();
  const collisions = new Map();
  const families = new Map(), unverified = new Set();
  const sessionID = id=>digest(source.tool,'session',id);
  const excludedSessions = new Set();
  const timingExcluded = new Set();
  const modern = new Set();
  const legacy = [];
  for (const root of ['.codex/sessions','.codex/archived_sessions']) {
    await source.files(root,[/^\d{4}$/, /^\d\d$/, /^\d\d$/],
      name=>/^(?:rollout-.+|codex)\.jsonl(?:\.zst)?$/.test(name), async path=>{
      turns?.beginFile();
      let session, project, inherited, previous, lastHash, context, sessionKey, envelope, gap = false;
      let sawResponse=false, broken=false;
      const location = p => {
        const direct=localDirectory(p.cwd);
        const result={project:direct?p.cwd:project};
        if (!source.git) return result;
        // A branch on a usage row without its own directory does not show
        // that it was still running in the session's starting worktree.
        const event=direct && !!p.git && typeof p.git==='object' && !Array.isArray(p.git);
        const facts=event ? p.git : result.project===project ? context : null;
        if (facts && typeof facts==='object' && !Array.isArray(facts)) result.git=gitFields({
          gitLocation:gitLocation(result.project),gitBranch:facts.branch,
          gitCommit:facts.commit_hash,gitEvidence:event?'event':'session'
        });
        return result;
      };
      await source.lines(path,line=>{
        const p = line.payload;
        if (line.type === 'session_meta') {
          if (session) {
            // Copied parent headers in forked logs never change the active thread.
            if (p?.id === session ? agents.get(sessionKey) !== roleEvidence(line,p) : !inherited) {
              agents.set(sessionKey,null);
              families.set(sessionKey,null);
            }
            requireValue(inherited);
            return;
          }
          session = identifier(p.id ?? p.session_id);
          sessionKey = sessionID(session);
          if (!p.id || p.source!=null && typeof p.source!=='string') timingExcluded.add(sessionKey);
          envelope = p.session_id;
          const evidence = roleEvidence(line,p);
          if (agents.has(sessionKey) && agents.get(sessionKey) !== evidence) agents.set(sessionKey,null);
          else agents.set(sessionKey,evidence);
          project = p.cwd;
          if(source.git) context = p.git;
          inherited = p.forked_from_id || p.parent_thread_id || p.source?.subagent?.thread_spawn?.parent_thread_id;
          const node={parent:inherited?sessionID(inherited):null,
            envelope:envelope!=null && envelope!==session?sessionID(envelope):null};
          const prior=families.get(sessionKey);
          if (!evidence || families.has(sessionKey) && (!prior || prior.parent!==node.parent || prior.envelope!==node.envelope)) {
            families.set(sessionKey,null);
          } else families.set(sessionKey,node);
          // Scope a non-human thread across all copies of its history. Its
          // measured usage and confirmed worker identity remain independent.
          if (inherited || p.thread_source != null || p.source?.subagent != null || p.source?.internal != null)
            excludedSessions.add(sessionKey);
          return;
        }
        const sameThread = p?.thread_id === session || (!inherited && p?.thread_id == null);
        // A different working directory invalidates the session header as
        // location evidence for later rows. A turn cannot supply a branch
        // or move ordinary project totals. Direct usage evidence still wins.
        if (context && p?.cwd!=null && (line.type==='turn_context' || line.type==='token_usage_record' ||
            p.type==='task_started' || p.type==='token_count') && gitLocation(p.cwd)!==gitLocation(project))
          context=undefined;
        if (turns && session && !excludedSessions.has(sessionKey)) {
          if (sameThread && consistentScope(line,p,session,turns.turnID)) turns.codex(line);
          else turns.gap();
        }
        if (line.type === 'turn_context' || p?.type === 'task_started') lastHash = null;
        if (line.type === 'token_usage_record') {
          requireValue(session);
          const key = ['response',identifier(p.response_id)];
          const proof = agents.get(sessionKey), original = source.eventID(key);
          if (proof && !roleMatches(line,p,session,envelope,proof!=='main' && proof!=='unmarked'))
            disputed.add(sessionKey+original);
          if (inherited && p.thread_id !== session) { source.partial = true; return; }
          requireValue(p.thread_id == null || p.thread_id === session);
          measured(line,p);
          const counts=codexUsage(p.usage);
          // Keep the published identity unchanged except when two sessions
          // actually claim it. Quarantine both copies until all headers and
          // replays have been read, including those in archived sessions.
          const prior=source.rows.get(original);
          if (prior && prior.session!==sessionKey && counts.total>0) {
            const local=source.eventID(['response',original,prior.session]);
            collisions.set(original,new Map([[prior.session,local]]));
            source.rows.delete(original);
            source.rows.set(local,{...prior,id:local});
            source.conflicts.add(original);
          }
          const copies=collisions.get(original);
          const localKey=copies?['response',original,sessionKey]:key;
          if (copies) copies.set(sessionKey,source.eventID(localKey));
          source.add(localKey,{session,...location(p),at:line.timestamp,model:p.model},counts);
          sawResponse=true;
          if(!copies && source.conflicts.has(original)) broken=true;
          // A reused ID cannot prove a complete turn, even on this machine.
          turns?.link(key);
          modern.add(session);
          return;
        }
        if (line.type !== 'event_msg' || p?.type !== 'token_count' || p.info == null) return;
        if (!sawResponse) broken=true;
        if (modern.has(session)) return;
        requireValue(session && !inherited);
        const info = p.info;
        measured(line,p,info);
        const last = info.last_token_usage == null ? null : codexUsage(info.last_token_usage);
        const total = info.total_token_usage;
        const meta = {session,...location(last?p:{}),at:line.timestamp,model:last ? p.model ?? info.model : null};
        const queue = (key,counts,reliable) => {
          legacy.push([key,meta,counts]);
          if (sameThread) turns?.link(key,reliable);
        };
        if (total && Object.keys(total).length) {
          lastHash = null;
          const current = codexUsage(total);
          if (previous?.total === current.total) {
            requireValue(JSON.stringify(previous) === JSON.stringify(current));
            return;
          }
          const change = delta(current,previous);
          if (last) {
            for (const k of Object.keys(last)) {
              if (change[k] != null && last[k] != null) requireValue(last[k] <= change[k]);
            }
            if (last.total < change.total) source.partial = true;
          }
          // A delta is attributable only after another snapshot inside this
          // very turn. A skipped change cannot establish a complete interval.
          const reliable = !gap && (last ? last.total===change.total : !!previous && turns?.hasSnapshot);
          previous = current;
          if (last || !gap) queue(['snapshot',session,current.total],last ?? change,reliable);
          else source.partial = true;
          gap = false;
        } else {
          requireValue(last);
          const hash = digest(p);
          if (hash !== lastHash) queue(['last',session,line.timestamp],last,true);
          lastHash = hash;
          gap = true;
        }
      }, false, ()=>{gap=true; broken=true; turns?.gap();}).catch(error=>{
        if(sessionKey) unverified.add(sessionKey);
        throw error;
      });
      if(sessionKey && (!sawResponse || broken)) unverified.add(sessionKey);
    });
  }
  // Archives can contain the same session in both variants. Response IDs take precedence.
  for (const [key,meta,counts] of legacy) {
    if (!modern.has(meta.session)) source.attempt(()=>source.add(key,meta,counts));
    else source.partial = true;
  }
  turns?.finish(excludedSessions,timingExcluded);
  for(const [original,copies] of collisions) {
    const localOnly=[...copies].every(([session,id])=>agents.get(session)==='main' &&
      families.get(session)?.parent===null && !disputed.has(session+original) && source.rows.has(id));
    for(const [session,id] of copies) {
      if (!localOnly) { unverified.add(session); source.rows.delete(id); source.partial=true; continue; }
      // The response still proves one main call. Its identity alone cannot
      // prove overlap with an older or differently scoped peer snapshot.
      Object.assign(source.rows.get(id),{stableID:false,call:true,subagent:false});
    }
  }
  for(const [session,proof] of agents) {
    if(proof && !familyRoot(session,families,unverified)) agents.set(session,null);
  }
  for (const row of source.rows.values()) {
    const proof = agents.get(row.session);
    if (!row.stableID || !proof || disputed.has(row.session+row.id)) continue;
    // An explicit session ID can establish ownership even if an older
    // header does not identify the client. Never infer a role from that.
    row.ownerVerified = true;
    if (proof!=='unmarked') row.subagent = proof!=='main';
  }
}

function claudeUsage(u) {
  measured(u);
  let writes = count(u.cache_creation_input_tokens);
  const split = u.cache_creation;
  if (split) {
    const short = count(split.ephemeral_5m_input_tokens);
    const long = count(split.ephemeral_1h_input_tokens);
    if (short != null && long != null) {
      writes ??= short + long;
      requireValue(writes === short + long);
    }
  }
  return disjoint(u.input_tokens,u.cache_read_input_tokens,writes,u.output_tokens,u.total_tokens);
}

export async function claude(source) {
  const turns = source.usageOnly ? null : new TurnEvidence(source);
  const commits = source.git ? new ClaudeCommits() : null;
  const capture = line => {
    if (!commits) return;
    if (source.gitVisible) {
      let time;
      try { time=Date.parse(date(line.timestamp)); } catch { /* missing or malformed */ }
      if (!source.gitVisible(time,gitLocation(line.cwd))) {
        // Invalidate matching tool IDs even on a later replay of the same
        // result. Neither the command nor the result may provide evidence.
        commits.capture({...line,isMeta:true,toolUseResult:undefined},source);
        return;
      }
    }
    commits.capture(line,source);
  };
  const sidechains = new Set(), advisorOwners = new Map();
  await source.files('.claude/projects',[child,child,/^subagents$/],name=>/^[^.].*\.jsonl$/.test(name),async path=>{
    turns?.beginFile();
    commits?.reset();
    await source.lines(path,line=>{
      const linked = turns?.claude(line);
      if (line.type !== 'assistant') {
        if (line.type === 'user') capture(line);
        return;
      }
      const message = line.message;
      measured(line,message);
      requireValue(message.role === 'assistant');
      const id = identifier(message.id);
      const meta = {at:line.timestamp,project:line.cwd,session:identifier(line.sessionId),model:message.model};
      if(source.git) meta.git=gitFields({gitLocation:gitLocation(line.cwd),gitBranch:line.gitBranch,gitEvidence:'event'});
      const counts=claudeUsage(message.usage);
      const messageKey = ['message',id];
      source.add(messageKey,meta,counts);
      if (line.isSidechain === true) sidechains.add(source.eventID(messageKey));
      if (counts.total>0) capture(line);
      if (linked) turns.link(messageKey);
      const iterations = message.usage.iterations ?? [];
      requireValue(Array.isArray(iterations));
      let ordinal = 0;
      for (const item of iterations) {
        if (item?.type !== 'advisor_message') continue;
        const key = ['advisor',id,ordinal++];
        const accepted = source.attempt(()=>{
          source.add(key,{...meta,model:item.model},claudeUsage(item));
          advisorOwners.set(source.eventID(key),source.eventID(messageKey));
          if (linked) turns.link(key);
          return true;
        });
        if (!accepted) turns?.gap();
      }
      // The terminal message and its advisor usage belong to this turn.
      if (linked && message.stop_reason === 'end_turn') turns.reset();
    },false,()=>{turns?.gap(); commits?.reset();});
  });
  // A stream prefix may carry the only sidechain flag while a later copy
  // adds the advisor. Apply it to the surviving usage rows after deduplication.
  for (const [advisor,owner] of advisorOwners) if (sidechains.has(owner)) sidechains.add(advisor);
  for (const id of sidechains) {
    const row = source.rows.get(id);
    if (row) row.claudeSidechain = true;
  }
  commits?.finish(source);
  turns?.finish();
}

const marker = ' DEBUG Setting token details for client token ring meta=';
const localLoop = /^\{[^{}]*?loop: "local_loop", action: "[a-zA-Z0-9_]+", modelName: "([^"\r\n]{1,160})", usedTokens: (\d+), maxTokens: \d+, inputTokens: (\d+), outputTokens: (\d+), cacheReadTokens: (\d+), cacheWriteTokens: (\d+)\}\r?$/;

export async function grok(source) {
  await source.files('.grok/agent-host-daemon',[],n=>/^daemon\.log(?:\.\d{1,5})?$/.test(n),path=>
    source.lines(path,text=>{
      const index = text.indexOf(marker);
      if (index < 0 || index > 35) return;
      requireValue(text.length <= 8192);
      const m = localLoop.exec(text.slice(index+marker.length));
      requireValue(m);
      const at = text.slice(0,index);
      source.add(['local',at],{at,model:m[1]},inclusive(+m[3],+m[5],+m[6],+m[4],+m[2]));
    },true));

  const sessions = new Map();
  await source.files('.grok/logs',[],n=>n==='unified.jsonl',path=>
    source.lines(path,line=>{
      const {msg,sid,ctx,ts} = line;
      if (!['model changed','session created','shell.turn.inference_done'].includes(msg)) return;
      const session = identifier(sid);
      const meta = sessions.get(session) ?? {session};
      if (msg === 'session created') sessions.set(session,{...meta,project:ctx.cwd});
      if (msg === 'model changed') sessions.set(session,{...meta,model:ctx.model});
      if (msg !== 'shell.turn.inference_done') return;
      measured(line,ctx);
      source.add(['cli',sid,ts,count(ctx.loop_index) ?? 1],{...meta,at:ts},
        inclusive(ctx.prompt_tokens,ctx.cached_prompt_tokens,null,ctx.completion_tokens,null,ctx.reasoning_tokens));
    }),true);
}

export async function gemini(source) {
  await source.files('.gemini/tmp',[child,/^chats$/],
    (name,parts)=>parts.length===2 && /^(?:session-.+|gemini)\.jsonl?$/.test(name),async(path,name,parts)=>{
    let session;
    const folder = parts[0];
    const project = /^[0-9a-f]{32,}$/i.test(folder) ? null : folder;
    const pending = new Set();
    const visit = msg => {
      if (msg.type !== 'gemini') return;
      requireValue(session);
      const id = identifier(msg.id);
      const u = msg.tokens;
      if (u == null) { pending.add(id); return; }
      pending.delete(id);
      measured(msg,u);
      const tool = count(u.tool) ?? 0;
      const thoughts = count(u.thoughts) ?? 0;
      requireValue((!tool || u.total != null) && (u.input != null || !tool) && (u.output != null || !thoughts));
      requireValue((count(u.cached) ?? 0) <= (count(u.input) ?? u.total));
      const counts = inclusive(u.input == null ? null : u.input + tool,u.cached,null,
        u.output == null ? null : count(u.output) + thoughts,u.total);
      source.add([session,id],{at:msg.timestamp,model:msg.model,project,session},counts);
    };
    if (name.endsWith('.jsonl')) {
      await source.lines(path,line=>{
        if (line.$set != null) return;
        if (line.startTime != null) {
          measured(line);
          session = identifier(line.sessionId);
        } else visit(line);
      });
    } else {
      const chat = await readJSON(path);
      measured(chat);
      session = identifier(chat.sessionId);
      requireValue(Array.isArray(chat.messages));
      for (const msg of chat.messages) source.attempt(()=>visit(msg));
    }
    if (pending.size) source.partial = true;
  });
}

// Cline CLI 3.x schema adapted from CodeBurn's cline-cli.ts (MIT, see CodeBurn-LICENSE.txt).
// Resolve only siblings admitted by Source.files, never metadata paths or environment overrides.
async function clineCLI(source) {
  const pairs = new Map(), noRollup = new Set(), rollups = [];
  const text = value => typeof value === 'string' && value.trim() || undefined;
  const time = (...values) => {
    for (const value of values) {
      if (value == null) continue;
      try { return date(value); } catch { /* try the session timestamp */ }
    }
    requireValue(false);
  };
  const tokens = u => {
    measured(u);
    return inclusive(u.inputTokens,u.cacheReadTokens,u.cacheWriteTokens,u.outputTokens,u.totalTokens);
  };
  await source.files('.cline/data/sessions',[taskID],(name,parts)=>parts.length===1 &&
    (name===parts[0]+'.json' || name===parts[0]+'.messages.json'),(path,name,[dir])=>{
    const pair = pairs.get(dir) ?? {};
    pair[name===dir+'.json'?'meta':'messages'] = path;
    pairs.set(dir,pair);
  });
  for (const [dir,pair] of pairs) {
    if (source.remaining < 0) break;
    try {
      requireValue(pair.meta);
      const meta = await readJSON(pair.meta,source);
      measured(meta);
      const explicit = text(meta.session_id);
      const session = identifier(explicit ?? dir);
      // Cline's fork copies both prior messages and metadata. Session start
      // cannot date an inherited message, and usage may cover the parent.
      const fork = meta.metadata?.fork;
      let forkedAt;
      if (fork != null) {
        noRollup.add(session);
        requireValue(identifier(text(fork.forkedFromSessionId)) !== session);
        forkedAt = date(fork.forkedAt);
      }
      const project = text(meta.workspace_root) ?? text(meta.cwd);
      const model = text(meta.model);
      const doc = pair.messages ? await readJSON(pair.messages,source) : {messages:[]};
      measured(doc);
      requireValue(Array.isArray(doc.messages));
      let sawMetrics = false;
      for (const [index,m] of doc.messages.entries()) {
        if (m?.role!=='assistant' || m.metrics==null) continue;
        source.attempt(()=>{
          measured(m);
          const counts = tokens(m.metrics);
          if (!counts.total) return;
          sawMetrics = true;
          noRollup.add(session);
          const at = time(m.ts,m.timestamp,forkedAt ? undefined : meta.started_at);
          if (forkedAt) {
            if (m.ts!=null && m.timestamp!=null) requireValue(date(m.ts)===date(m.timestamp));
            if (at < forkedAt) return;
            requireValue(at !== forkedAt);
          }
          const actual = text(m.modelInfo?.id);
          const id = text(m.id);
          source.add(id ? ['cli-message',session,identifier(id)] : ['cli-index',session,index],{
            session,project,model:actual ?? model,selected:!actual,identified:!!explicit,
            at
          },counts);
        });
      }
      // aggregateUsage also includes independently recorded child sessions.
      if (forkedAt && !sawMetrics && meta.metadata?.usage!=null) source.partial = true;
      if (!noRollup.has(session) && meta.metadata?.usage!=null) {
        measured(meta.metadata);
        const counts = tokens(meta.metadata.usage);
        if (counts.total) rollups.push({session,project,model,selected:true,
          at:time(meta.ended_at,meta.started_at),counts});
      }
    } catch (error) { source.error(error); }
  }
  // A copied directory may supply details later in the same scan. A later
  // refresh replaces the whole snapshot, so obsolete rollups cannot accumulate.
  for (const row of rollups) if (!noRollup.has(row.session))
    source.attempt(()=>source.add(['cli-rollup',row.session],row,row.counts));
}

export async function tasks(source, platform) {
  const cline = source.tool === 'cline';
  // Kilo has no stable request identity shared by the old editor and the new DB.
  // Match the native ledger by keeping the first format per UTC day.
  const dbDays = new Set(Array.from(source.rows.values(),event=>event.at.slice(0,10)));
  if (cline) await clineCLI(source);
  const base = 'Library/Application Support';
  const extension = cline ? 'saoudrizwan.claude-dev' : 'kilocode.kilo-code';
  const roots = ['Code','Code - Insiders','VSCodium'].map(name=>[base,name,'User/globalStorage',extension,'tasks'].join('/'));
  if (cline) roots.unshift('.cline/data/tasks');
  for (const root of roots) {
    await source.files(root,[taskID],(n,parts)=>parts.length===1 && n==='ui_messages.json',async(path,name,[session])=>{
      const messages = await readJSON(path);
      requireValue(Array.isArray(messages));
      for (const m of messages) {
        if (m?.type !== 'say' || m.say !== 'api_req_started') continue;
        source.attempt(()=>{
          const u = JSON.parse(m.text);
          measured(m,u);
          requireValue(Number.isSafeInteger(m.ts) && m.ts >= 1e12);
          if (dbDays.has(new Date(m.ts).toISOString().slice(0,10))) { source.partial = true; return; }
          requireValue(count(u.tokensIn) != null && count(u.tokensOut) != null);
          if (!u.tokensIn && !u.tokensOut) { requireValue(!u.cacheReads && !u.cacheWrites); return; }
          // A subtotal without both cache counters is not a complete usage total.
          const counts = disjoint(u.tokensIn,u.cacheReads,u.cacheWrites,u.tokensOut,u.totalTokens);
          source.add(['task',session,m.ts],{session,model:u.model,at:m.ts},counts);
        });
      }
    });
  }
}
