import { isAbsolute } from 'node:path';
import { Source } from './core.mjs';
import { codex, claude, grok, gemini, tasks } from './logs.mjs';
import { antigravity, openCode, copilot } from './databases.mjs';

const readers = new Map([
  ['codex',codex], ['claude',claude], ['grok',grok], ['gemini',gemini],
  ['antigravity',antigravity], ['opencode',openCode], ['copilot',copilot],
  ['cline',tasks], ['kilo',async (source,platform) => {
    await openCode(source);
    await tasks(source,platform);
  }],
]);

// The last common observation precedes the first reader. Never infer it from
// the most recent event, or from the time a file was copied or re-exported.
export async function scanSnapshot(options) {
  const capturedAt = new Date().toISOString();
  return {capturedAt,...await scan(options)};
}

/** Only inspect the selected tools in the supplied local home. */
export async function scan({home,platform=process.platform,tools,git=false,usageOnly=false,beforeSource}) {
  if (typeof home !== 'string' || !isAbsolute(home) || home.includes('\0')) throw new TypeError('Absolute home required');
  if (platform !== 'darwin') throw new TypeError('Unsupported platform');
  if (!Array.isArray(tools) || !Array.from(tools).every(tool=>readers.has(tool))) throw new TypeError('Explicit tool list required');
  const events = [], sources = [];
  for (const tool of new Set(tools)) {
    if (beforeSource) await beforeSource(tool);
    const reader = new Source(tool, home);
    // Paired devices need amounts and ownership, never task or Git evidence.
    reader.usageOnly = usageOnly === true;
    reader.git = !reader.usageOnly && git === true;
    await readers.get(tool)(reader,platform);
    const result = reader.result();
    for (const event of result.events) events.push(event);
    sources.push(result.source);
  }
  events.sort((a,b) => a.at < b.at ? -1 : a.at > b.at ? 1 : 0);
  return {events,sources};
}
