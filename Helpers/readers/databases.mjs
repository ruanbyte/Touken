// Database formats from CodeBurn (© 2026 AgentSeal, MIT, see CodeBurn-LICENSE.txt)
// and UsageCore ImportDatabase. No transcript joins, fallback estimates or network probes.
import { pathToFileURL } from 'node:url';
import { count, disjoint, identifier, inclusive, measured, readJSON, regularFile, requireValue } from './core.mjs';
import { generation, stepDate, statusLines } from './antigravity.mjs';

function columns(db, table) {
  const entry = db.prepare('SELECT type,sql FROM sqlite_schema WHERE name=?').get(table);
  if (entry?.type !== 'table' || !/^CREATE TABLE\s/i.test(entry.sql)) return new Set();
  // The callers use a closed set of table and column names.
  return new Set(db.prepare('SELECT * FROM main.'+table+' LIMIT 0').columns().map(c=>c.name));
}

function select(fields, names) {
  return names.map(col=>fields.has(col)?col:'NULL AS '+col).join(',');
}

async function readDatabase(source,path,parse) {
  // Immutable SQLite skips live WAL pages, but also never creates/updates a -shm or -wal.
  // Never claim full coverage if a writer may have newer data in a journal.
  for (const suffix of ['-wal','-journal']) {
    try { if ((await regularFile(path+suffix)).size) source.partial = true; }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  const { DatabaseSync } = await import('node:sqlite');
  const before = await regularFile(path);
  const uri = pathToFileURL(path).href+'?immutable=1&mode=ro';
  const db = new DatabaseSync(uri,{readOnly:true,allowExtension:false});
  try {
    db.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;');
    parse(db);
  } finally { db.close(); }
  const after = await regularFile(path);
  if (before.ino !== after.ino || before.size !== after.size || before.mtimeMs !== after.mtimeMs) source.partial = true;
}

// The migrated schema moved providerID from the message to its model ref.
// Project only the registered door, never an arbitrary provider value.
function providerRoute(value) {
  if (typeof value!=='string' || value.length>64) return;
  if (value.trim().toLowerCase()==='bedrock' || value==='amazon-bedrock') return 'bedrock';
  if (value==='openrouter') return 'openrouter';
  if (value==='google-vertex' || value==='google-vertex-anthropic') return 'vertex';
}
function openMessage(source, row, session, id, at, project) {
  if (row.role === 'user') return;
  requireValue(row.role === 'assistant' || row.role === 'model');
  const tokens = row.tokens ?? {}, usage = row.usage ?? {}, cache = tokens.cache ?? {};
  measured(row,tokens,cache,usage);
  const input = tokens.input ?? usage.input_tokens;
  const read = cache.read ?? usage.cache_read_input_tokens;
  const write = cache.write ?? usage.cache_creation_input_tokens;
  const output = count(tokens.output ?? usage.output_tokens);
  const reasoning = count(tokens.reasoning) ?? 0;
  requireValue(output != null || !reasoning);
  const counts = disjoint(input,read,write,output == null ? null : output+reasoning,tokens.total ?? usage.total_tokens);
  const model = row.modelID ?? row.model?.id ?? row.model;
  const direct=providerRoute(row.providerID), nested=providerRoute(row.model?.providerID);
  const billingConflict=row.providerID!=null && row.model?.providerID!=null && direct!==nested;
  source.add(['message',identifier(session),identifier(id)],{
    session,at,model,project:project ?? row.path?.cwd,route:direct??nested,billingConflict
  },counts);
}

function openDatabase(source, db) {
  let recognized = false;
  for (const [sessions,messages,v2] of [['session','message',false],['session_v2','session_message',true]]) {
    const sessionCols = columns(db,sessions), messageCols = columns(db,messages);
    if (!sessionCols.size && !messageCols.size) continue;
    if (!sessionCols.has('id') || !['session_id','id','time_created','data',...(v2?['type']:[])].every(c=>messageCols.has(c))) {
      source.unsupported = true;
      continue;
    }
    recognized = true;
    const projects = new Map();
    const summary = new Set();
    const fields = select(sessionCols,['directory','tokens_input','tokens_output']);
    for (const s of db.prepare('SELECT id,'+fields+' FROM main.'+sessions).iterate()) {
      projects.set(s.id,s.directory);
      if (s.tokens_input > 0 || s.tokens_output > 0) summary.add(s.id);
    }
    const query = 'SELECT id,session_id,time_created,'+(v2?'type':'NULL AS type')+
      ',CASE WHEN length(data)<=8388608 THEN data END AS data FROM main.'+messages;
    for (const row of db.prepare(query).iterate()) source.attempt(()=>{
      if (v2 && !['assistant','compaction'].includes(row.type)) return;
      requireValue(projects.has(row.session_id) && row.data != null);
      const data = JSON.parse(typeof row.data === 'string' ? row.data : Buffer.from(row.data).toString('utf8'));
      if (v2) data.role = 'assistant';
      if (data.role === 'user' || (row.type === 'compaction' && !data.tokens && !data.usage)) return;
      openMessage(source,data,row.session_id,row.id,row.time_created,projects.get(row.session_id));
      summary.delete(row.session_id);
    });
    if (summary.size) source.partial = true; // A session roll-up has no reliable per-request date.
  }
  if (!recognized) source.unsupported = true;
}

export async function openCode(source) {
  const tool = source.tool;
  const root = '.local/share/'+tool;
  await source.files(root,[],name=>name.startsWith(tool) && /^[\w.-]+\.db$/.test(name),
    path=>readDatabase(source,path,db=>openDatabase(source,db)));
  if (tool !== 'opencode') return;
  await source.files(root+'/storage/message',[/^ses_[\w-]+$/],
    (n,parts)=>parts.length===1 && /^msg_[\w-]+\.json$/.test(n),async(path,name,[session])=>{
      const row = await readJSON(path);
      requireValue(row.sessionID === session && row.id === name.slice(0,-5));
      openMessage(source,row,session,row.id,row.time?.created);
    });
}

export async function copilot(source) {
  await source.files('.copilot',[],n=>n==='session-store.db',path=>readDatabase(source,path,db=>{
    const cols = columns(db,'assistant_usage_events');
    if (!['id','session_id','created_at','input_tokens','output_tokens'].every(c=>cols.has(c))) {
      source.unsupported = true;
      return;
    }
    const sessions = columns(db,'sessions');
    const projects = new Map();
    if (sessions.has('id')) {
      const fields = select(sessions,['cwd','repository']);
      for (const s of db.prepare('SELECT id,'+fields+' FROM main.sessions').iterate()) projects.set(s.id,s.cwd ?? s.repository);
    }
    const fields = select(cols,['model','cache_read_tokens','cache_write_tokens','reasoning_tokens']);
    const query = 'SELECT id,session_id,created_at,input_tokens,output_tokens,'+fields+' FROM main.assistant_usage_events';
    for (const row of db.prepare(query).iterate()) source.attempt(()=>{
      const session = identifier(row.session_id);
      requireValue(Number.isSafeInteger(row.id) && row.id>0);
      let at = row.created_at;
      if (/^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d(?:\.\d+)?$/.test(at)) at = at.replace(' ','T')+'Z';
      const counts = inclusive(row.input_tokens,row.cache_read_tokens,row.cache_write_tokens,
        row.output_tokens,null,row.reasoning_tokens);
      source.add([session,row.id,at],{at,session,model:row.model,project:projects.get(session)},counts);
    });
  }),true);
}

function antigravityDB(source,db,session) {
  if (!columns(db,'gen_metadata').has('data')) { source.unsupported = true; return; }
  const steps = new Map();
  if (columns(db,'steps').has('metadata')) {
    for (const row of db.prepare('SELECT idx,CASE WHEN length(metadata)<=1048576 THEN metadata END AS data FROM main.steps').iterate()) {
      try { steps.set(row.idx,stepDate(row.data)); }
      catch { /* An optional step is only required if its generation has no timestamp. */ }
    }
  }
  let found = false;
  for (const row of db.prepare('SELECT CASE WHEN length(data)<=8388608 THEN data END AS data FROM main.gen_metadata').iterate()) {
    source.attempt(()=>{
      const {key,at,model,counts,retry} = generation(row.data,steps);
      source.add(['generation',key],{session,at,model},counts);
      if (retry) source.partial = true;
      found = true;
    });
  }
  return found;
}

export async function antigravity(source,platform) {
  const sessions = new Set();
  const roots = ['antigravity','antigravity-cli','antigravity-ide','antigravity-acp'].map(n=>'.gemini/'+n+'/conversations');
  const orca = 'Library/Application Support/orca/';
  if (platform === 'darwin') roots.push(orca+'antigravity-chat/antigravity-acp/conversations');
  const accept = n=>/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.(?:db|pb)$/i.test(n);
  const visit = async (path,name)=>{
    if (name.endsWith('.pb')) { source.unsupported = true; return; }
    const session = name.slice(0,-3).toLowerCase();
    await readDatabase(source,path,db=>{
      if (antigravityDB(source,db,session)) sessions.add(session);
    });
  };
  for (const root of roots) await source.files(root,[],accept,visit);
  if (platform === 'darwin') {
    await source.files(orca+'agy-sessions',[/^[^.]/,/^conversations$/],
      (name,parts)=>parts.length===2 && accept(name),visit,true);
  }
  await source.files('.cache/codeburn',[],n=>/^antigravity(?:-statusline)?\.jsonl$/.test(n),
    path=>statusLines(source,path,sessions),true);
}
