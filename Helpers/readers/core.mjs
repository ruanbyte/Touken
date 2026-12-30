// Accounting conventions adapted from CodeBurn (© 2026 AgentSeal, MIT, see CodeBurn-LICENSE.txt)
// and Touken UsageCore. Keep all provider payloads out of the public result.
import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { lstat, open, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { createZstdDecompress } from 'node:zlib';
import { compose } from 'node:stream';

export function requireValue(condition) {
  if (!condition) throw new Error('Unsupported usage record');
}
export function identifier(value) {
  requireValue(typeof value === 'string' && value.trim() && value.length <= 512);
  return value;
}
export function digest(...parts) {
  return createHash('sha256').update(JSON.stringify(parts)).digest('hex').slice(0,32);
}
export function measured(...objects) {
  for (const obj of objects) {
    requireValue(obj && typeof obj === 'object' && !Array.isArray(obj));
    for (const key of ['estimated','isEstimated','costIsEstimated','is_estimated','tokensEstimated']) {
      requireValue(!(key in obj) || obj[key] === false);
    }
    requireValue(!/^estimat/i.test(obj.source));
  }
}
export function count(value) {
  if (value == null) return null;
  requireValue(Number.isSafeInteger(value) && value >= 0 && value <= 1e12);
  return value;
}

// A measured total can be used without a split. Never fill absent buckets with zero.
export function disjoint(input, cacheRead, cacheWrite, output, total) {
  const parts = [input,cacheRead,cacheWrite,output].map(count);
  const sum = parts.reduce((a,b)=>a+b,0);
  if (parts.includes(null)) requireValue(count(total) != null && total >= sum);
  else requireValue(total == null || total === sum);
  return {input:parts[0],cacheRead:parts[1],cacheWrite:parts[2],output:parts[3],total:count(total ?? sum)};
}

// Inclusive prompts require both cache counters to isolate ordinary input.
// Keep the measured total and leave any unclassified residual to report().
export function inclusive(prompt, cacheRead, cacheWrite, output, total, reasoning) {
  prompt = count(prompt);
  cacheRead = count(cacheRead);
  cacheWrite = count(cacheWrite);
  output = count(output);
  requireValue((count(reasoning) ?? 0) <= (output ?? 0));
  if (prompt != null && output != null) {
    requireValue((cacheRead ?? 0) + (cacheWrite ?? 0) <= prompt);
    requireValue(total == null || total === prompt + output);
    total = prompt + output;
  } else {
    requireValue(prompt == null && output == null);
  }
  const input = prompt == null || cacheRead == null || cacheWrite == null ? null : prompt - cacheRead - cacheWrite;
  return disjoint(input,cacheRead,cacheWrite,output,total);
}
export function delta(current, previous) {
  if (!previous) return current;
  const parts = ['input','cacheRead','cacheWrite','output','total'].map(key =>
    current[key] == null || previous[key] == null ? null : current[key] - previous[key]);
  return disjoint(...parts);
}

export function date(value) {
  if (typeof value === 'string') {
    requireValue(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/.test(value));
    const day = value.slice(0,10);
    requireValue(new Date(day).toISOString().startsWith(day));
    value = Date.parse(value);
  } else {
    requireValue(Number.isSafeInteger(value));
    if (value < 1e12) value *= 1000;
  }
  requireValue(value >= 1e12 && value <= Date.now()+300000);
  return new Date(value).toISOString();
}
function projectName(value) {
  if (typeof value !== 'string' || value.length > 4096) return null;
  const part = value.split(/[\\/]/).filter(Boolean).at(-1);
  return part && part !== '.' && part !== '..' && /^[\p{L}\p{N}\p{M} _().@+#-]{1,128}$/u.test(part) ? part : null;
}
// Adapted from CodeBurn src/models.ts. Only preserve the two known Bedrock
// vendor/model families. Never interpret a path, display label or alias as an ID.
export function bedrockModel(value) {
  return typeof value==='string' && value.length<=128 &&
    /^(?:(?:us|eu|apac|global|jp|au|us-gov)\.)?(?:anthropic\.claude|openai\.gpt)-[a-z0-9][a-z0-9.-]*(?:-v\d+:\d+)?$/i.test(value);
}
export function routeFor(row) {
  if (row.archiveTime || row.cumulative || row.selected || row.billingConflict) return;
  if (['bedrock','openrouter','vertex'].includes(row.route)) return row.route;
  if (bedrockModel(row.model)) return 'bedrock';
}
function modelName(value) {
  if (typeof value !== 'string' || value.length > 128) return null;
  if (bedrockModel(value)) return value;
  const model = value.split('/').at(-1);
  return /^(?:gpt|o[134]|claude|gemini|grok|deepseek|qwen|llama|mistral|kimi|glm|composer)(?:[-. _][a-z0-9. _()\-]+)?$/i.test(model) ? model : null;
}

// Conflicts invalidate classification, not usage. Keep a marker so reloading
// a saved snapshot cannot restore a discarded route from the model name.
export function reconcileBilling(a,b) {
  if (!a.billingConflict && !b.billingConflict && a.route===b.route && a.billing===b.billing) return;
  for (const row of [a,b]) {
    delete row.route;
    delete row.billing;
    row.billingConflict=true;
  }
}

function denied() {
  return Object.assign(new Error('Not a regular local history file'),{code:'EACCES'});
}
export async function regularFile(path) {
  const info = await lstat(path);
  if (!info.isFile() || info.nlink !== 1) throw denied();
  return info;
}
async function withFile(path, fn) {
  const handle = await open(path,constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.nlink !== 1) throw denied();
    return await fn(handle, info);
  } finally { await handle.close(); }
}

export async function readJSON(path, budget) {
  return withFile(path, async (handle, info) => {
    requireValue(info.size <= 32 * 1024 * 1024);
    if (budget) requireValue((budget.remaining -= info.size) >= 0);
    return JSON.parse(await handle.readFile('utf8'));
  });
}

// Explicit user imports only. Some tools write UTF-16LE with
// a BOM by default. Never guess a legacy code page or replace invalid bytes.
export function parseImportedJSON(bytes) {
  const encoding = bytes[0] === 0xff && bytes[1] === 0xfe ? 'utf-16le' : 'utf-8';
  return JSON.parse(new TextDecoder(encoding, {fatal:true}).decode(bytes));
}

export async function readBook(path) {
  return withFile(path, async (handle, info) => {
    requireValue(info.size <= 32 * 1024 * 1024);
    const bytes = await handle.readFile();
    requireValue(bytes.length === info.size && (await handle.stat()).mtimeMs === info.mtimeMs);
    return parseImportedJSON(bytes);
  });
}

const maxLine = 10 * 1024 * 1024;
export class Source {
  // One private observation per label and tool for this scan only. A second
  // distinct location replaces the first with a marker. Never visit the path
  // or attach it (or a stable key derived from it) to a usage record.
  #projectOrigins = new Map();

  constructor(tool, home) {
    this.tool = tool;
    this.home = home;
    this.rows = new Map();
    this.conflicts = new Set();
    this.remaining = 512 * 1024 * 1024;
    this.entriesLeft = 120000;
  }

  attempt(fn) {
    try { return fn(); }
    catch { this.partial = true; }
  }

  eventID(key) { return digest(this.tool,'event',key); }

  add(key, {at,session,project,model,git,selected,identified,route,billingConflict}, counts) {
    if (counts.total === 0) return;
    const id = this.eventID(key);
    if (this.conflicts.has(id)) return;
    const event = {id,tool:this.tool,at:date(at),project:projectName(project),
      session:session == null ? null : digest(this.tool,'session',identifier(session)),
      model:modelName(model),...counts,...git};
    if (event.project) {
      const first = this.#projectOrigins.get(event.project);
      if (first === undefined) this.#projectOrigins.set(event.project,project);
      else if (first !== null && first !== project) this.#projectOrigins.set(event.project,null);
    }
    // Some legacy formats only have a time or running counter. Their local
    // index key cannot prove that two machines observed the same event.
    event.stableID = (this.tool==='codex' && key[0]==='response') ||
      (this.tool==='claude' && ['message','advisor'].includes(key[0])) ||
      this.tool==='gemini' || (['opencode','kilo'].includes(this.tool) && key[0]==='message') ||
      (this.tool==='antigravity' && key[0]==='generation');
    if ((this.tool==='codex' && key[0]==='snapshot') ||
        (this.tool==='antigravity' && key[0]==='status')) event.cumulative = true;
    if (this.tool === 'claude' && key[0] === 'advisor') event.auxiliary = true;
    if (this.tool === 'grok' && event.model) event.selected = true;
    if (this.tool === 'cline') {
      if (key[0] === 'cli-rollup') event.cumulative = true;
      if (key[0] === 'cli-message' && identified) event.stableID = true;
      if (selected && event.model) event.selected = true;
    }
    if (billingConflict) event.billingConflict=true;
    else {
      const resolved=routeFor({route,model:event.model,cumulative:event.cumulative,selected:event.selected});
      if (resolved) event.route=resolved;
    }
    const prior = this.rows.get(id);
    if (prior) {
      reconcileBilling(prior,event);
      // Conflicting location evidence must not remove a valid usage record.
      const locationKeys = new Set([...Object.keys(event),...Object.keys(prior)].filter(k=>k.startsWith('git')));
      if ([...locationKeys].some(k=>prior[k]!==event[k])) {
        for(const k of locationKeys) { delete event[k]; delete prior[k]; }
      }
      // A streamed Claude message can carry a zero-output prefix. Retain the first date.
      if (this.tool === 'claude' && prior.output !== event.output) {
        const [prefix,final] = prior.output === 0 ? [prior,event] : [event,prior];
        if (prefix.output === 0 && final.output > 0 && prefix.at <= final.at &&
            final.total === prefix.total + final.output &&
            ['session','project','model','input','cacheRead','cacheWrite'].every(k=>prefix[k]===final[k])) {
          this.rows.set(id,{...final,at:prefix.at});
          return;
        }
      }
      for (const field of Object.keys(event)) {
        if (field === 'at' && this.tool === 'claude') {
          if (prior.at < event.at) event.at = prior.at;
          continue;
        }
        if (field === 'session' && this.tool === 'antigravity') { event.session = prior.session; continue; }
        if (event[field] == null) event[field] = prior[field];
        if (prior[field] != null && prior[field] !== event[field]) {
          this.rows.delete(id);
          this.conflicts.add(id);
          this.partial = true;
          return;
        }
      }
      // Partial copies can agree on the total, yet jointly exceed that total.
      try { disjoint(event.input,event.cacheRead,event.cacheWrite,event.output,event.total); }
      catch {
        this.rows.delete(id);
        this.conflicts.add(id);
        this.partial = true;
        return;
      }
    }
    this.rows.set(id,event);
  }

  async lines(path, fn, raw=false, onGap=()=>{}) {
    await withFile(path, async (handle, info) => {
      if (!info.size) return;
      const source = handle.createReadStream({autoClose:false,end:info.size-1});
      const stream = path.endsWith('.zst') ? compose(source,createZstdDecompress()) : source;
      let pending = '', skip = false;
      const line = text => {
        if (!text.trim()) return;
        try { fn(raw ? text : JSON.parse(text)); }
        catch { this.partial = true; onGap(); }
      };
      stream.setEncoding('utf8');
      for await (const chunk of stream) {
        this.remaining -= Buffer.byteLength(chunk);
        requireValue(this.remaining >= 0);
        const lines = chunk.split('\n');
        for (let i=0;i<lines.length;i++) {
          if (!skip) pending += lines[i];
          if (!skip && pending.length > maxLine) {
            this.partial = skip = true;
            pending = '';
            onGap();
          }
          if (i < lines.length-1) {
            if (!skip) line(pending);
            pending = '';
            skip = false;
          }
        }
      }
      if (!skip) line(pending);
    });
  }

  error(error) {
    if (['EPERM','EACCES','ELOOP'].includes(error.code)) this.denied = true;
    else this.partial = true;
  }

  // Match only the declared path components, including intermediate directories.
  // Never use paths obtained from a conversation record or follow a directory symlink.
  async files(root, dirs, accepts, visit, requireFile=false) {
    let base = this.home;
    try {
      for (const part of root.split('/')) {
        base = join(base,part);
        const info = await lstat(base);
        if (!info.isDirectory()) throw denied();
      }
    } catch (error) {
      if (error.code !== 'ENOENT') this.error(error);
      return;
    }
    if (!requireFile) this.found = true;
    const walk = async (dir, parts) => {
      let entries;
      try { entries = await readdir(dir,{withFileTypes:true}); }
      catch (error) { this.error(error); return; }
      // Visit recent dated Codex directories before older ones if the budget is exhausted.
      if (this.tool === 'codex') entries.sort((a,b)=>b.name.localeCompare(a.name));
      for (const entry of entries) {
        if (--this.entriesLeft < 0 || this.remaining < 0) { this.partial = true; return; }
        const { name } = entry;
        const path = join(dir,name);
        try {
          if (accepts(name,parts)) {
            this.found = true;
            await regularFile(path);
            await visit(path,name,parts);
          } else if (dirs[parts.length]?.test(name)) {
            if (entry.isSymbolicLink()) throw denied();
            if (entry.isDirectory()) await walk(path,[...parts,name]);
          }
        } catch (error) { this.error(error); }
      }
    };
    await walk(base,[]);
  }

  result() {
    const events = [...this.rows.values()];
    // Measure primary responses only after streaming prefixes and duplicates
    // have been resolved. A legacy running counter can cover multiple calls.
    for (const row of events) {
      if (this.#projectOrigins.get(row.project) === null) row.projectAmbiguous = true;
      if (row.auxiliary) row.call = false;
      else if (this.tool === 'claude' && row.output > 0 ||
               this.tool === 'codex' && row.stableID) row.call = true;
    }
    const count = events.length;
    let status = this.found ? 'empty' : 'missing';
    if (this.unsupported) status = 'unsupported';
    if (this.partial) status = 'partial';
    if (this.denied) status = 'denied';
    if (count) {
      const missing = events.some(e => e.input == null || e.cacheRead == null || e.cacheWrite == null || e.output == null);
      status = missing || this.denied || this.unsupported || this.partial ? 'partial' : 'ok';
    }
    const detailsOnly = status === 'partial' && !this.denied && !this.unsupported && !this.partial;
    return {events,source:{tool:this.tool,status,count,...(detailsOnly?{partialDetailsOnly:true}:{})}};
  }
}
