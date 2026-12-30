// Protobuf field numbers adapted from CodeBurn (© 2026 AgentSeal, MIT, see
// CodeBurn-LICENSE.txt) and UsageCore AntigravityGeneration. Only decode
// accounting metadata, avoiding transcript content and tool payloads.
import { count, delta, disjoint, identifier, measured, requireValue } from './core.mjs';

function decoder(bytes) {
  requireValue(bytes instanceof Uint8Array);
  let index = 0;
  function integer() {
    let value = 0;
    for (let n=0;n<10;n++) {
      const byte = bytes[index++];
      requireValue(byte != null && (n<9 || byte<2));
      value += (byte & 127) * 2**(7*n);
      if (byte < 128) return value;
    }
    throw new Error('Invalid protobuf integer');
  }
  function fields() {
    const result = new Map();
    for (let n=0;index<bytes.length;n++) {
      const tag = integer();
      requireValue(tag>=8 && tag<=0xffffffff && n<4096);
      const id = tag>>>3, wire = tag&7;
      let value;
      if (wire===0) value = integer();
      else {
        requireValue([1,2,5].includes(wire));
        const length = wire===2 ? integer() : wire===1 ? 8 : 4;
        // Length-delimited fields start after the length varint.
        const end = index + length;
        requireValue(length >= 0 && end <= bytes.length);
        value = wire===2 ? bytes.subarray(index,end) : false;
        index = end;
      }
      const list = result.get(id) ?? [];
      list.push(value);
      result.set(id,list);
    }
    return result;
  }
  return {integer,fields};
}

function field(fields,id) {
  const list = fields.get(id) ?? [];
  requireValue(list.length<=1);
  return list[0];
}
function text(bytes) {
  if (bytes == null) return null;
  requireValue(bytes instanceof Uint8Array && bytes.length>0 && bytes.length<=256);
  return new TextDecoder('utf-8',{fatal:true}).decode(bytes);
}
function time(value) {
  if (typeof value === 'number') return value;
  if (value?.length<=64 && value[4]===45) return text(value);
  const timestamp = decoder(value).fields();
  const seconds = count(field(timestamp,1));
  const nanos = count(field(timestamp,2)) ?? 0;
  requireValue(seconds != null && nanos<1e9);
  return seconds*1000+Math.floor(nanos/1e6);
}

export function stepDate(bytes) {
  return time(field(decoder(bytes).fields(),1));
}

export function generation(bytes,steps) {
  const root = decoder(bytes).fields();
  const chat = decoder(field(root,1)).fields();
  const usage = decoder(field(chat,4)).fields();
  const key = identifier(text(field(usage,11)));
  const input = count(field(usage,2)), output = count(field(usage,3));
  requireValue(input != null && output != null && input+output>0);
  const reasoning = count(field(usage,9)), visible = count(field(usage,10));
  const sum = (reasoning ?? 0)+(visible ?? 0);
  requireValue(sum<=output && (reasoning == null || visible == null || sum===output));
  // Only this protobuf encoding elides default zero cache values.
  const counts = disjoint(input,field(usage,5) ?? 0,field(usage,4) ?? 0,output);
  const model = text(field(chat,21) ?? field(chat,19));
  const timing = field(chat,9);
  const created = timing && field(decoder(timing).fields(),4);
  const at = created != null ? time(created) : steps.get(decoder(root.get(2)?.[0]).integer());
  const retry = (chat.get(17) ?? []).some(raw=>decoder(raw).fields().has(5));
  return {key,at,model,counts,retry};
}

export async function statusLines(source,path,sessions) {
  const stable = new Map(), pending = new Map();
  await source.lines(path,line=>{
    const session = identifier(line.conversationId).toLowerCase();
    if (sessions.has(session)) return;
    const u = line.usage;
    measured(line,u);
    const counts = disjoint(u.inputTokens,u.cacheReadInputTokens,u.cacheCreationInputTokens,u.outputTokens);
    const model = identifier(line.model);
    const signature = JSON.stringify(counts);
    const last = stable.get(session), first = pending.get(session);
    if (last) requireValue(Date.parse(line.at)>=Date.parse(last.at));
    if (last?.signature === signature) {
      if (pending.delete(session)) source.partial = true;
      return;
    }
    // Two consecutive matching observations establish a stable cumulative reading.
    if (first?.signature !== signature || first.model !== model) {
      if (first) source.partial = true;
      pending.set(session,{at:line.at,model,signature});
      return;
    }
    requireValue(Date.parse(line.at)>Date.parse(first.at));
    source.add(['status',session,counts.total],{at:first.at,session,model},delta(counts,last?.counts));
    pending.delete(session);
    stable.set(session,{at:line.at,counts,signature});
  });
  if (pending.size) source.partial = true;
}
