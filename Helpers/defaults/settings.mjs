const limit = 1024 * 1024
function reject() { throw new Error('invalidSettings') }

// A syntax guard for display and storage, not a claim of provider availability.
export function validModel(value) {
  if (typeof value !== 'string' || value.length > 128 ||
      !/^[a-z0-9][a-z0-9_-]*(?:\.[a-z0-9_-]+)*(?:[:@]\d+)?(?:\[1m\])?$/i.test(value)) return false
  if (/^(?:null|none|undefined|unknown|synthetic)$/i.test(value)) return false
  if (/(?:^|[._-])(?:sk[-_]|gh[pousr]_|github_pat_|xox[baprs]-|(?:AKIA|ASIA)[A-Z0-9]|AIza|eyJ.*\.|glpat-|npm_|pypi-)/i.test(value)) return false
  return !/(?:^|[._-])(?:api[-_]?key|secret|token|password|bearer|authorization)(?:$|[._-])/i.test(value)
}

export function validDays(value) {
  return Number.isSafeInteger(value) && value >= 1 && value <= 36500
}

const model = { name:'model', valid:validModel }
const retention = { name:'cleanupPeriodDays', valid:validDays }

// JSON.parse can round a fractional literal to an integer. Check the exact
// decimal point after applying any exponent, and splice the entire literal.
function daysEnd(text, start) {
  const token = /^(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?(?=[\s,}])/.exec(text.slice(start))
  if (!token) reject()
  const [literal, whole, fraction = '', exponent = '0'] = token
  const point = whole.length + Number(exponent)
  if (point <= 0 || /[1-9]/.test((whole + fraction).slice(point))) reject()
  return start + literal.length
}

function inspect(bytes, setting) {
  if (bytes !== null && (!Buffer.isBuffer(bytes) || bytes.length > limit)) reject()
  let text, settings
  try {
    text = bytes === null ? '{\n}\n' : new TextDecoder('utf-8', { fatal:true, ignoreBOM:true }).decode(bytes)
    settings = JSON.parse(text)
  } catch { reject() }
  if (!settings || typeof settings !== 'object' || Array.isArray(settings)) reject()
  const present = Object.hasOwn(settings, setting.name)
  const current = present ? settings[setting.name] : null
  if (present && !setting.valid(current)) reject()

  // JSON.parse checked the syntax, but silently accepts duplicate keys and
  // rounds large numbers. Inspect keys at every depth and edit by offsets.
  const tokens = /"(?:[^"\\]|\\.)*"(\s*:\s*)?|[{}\[\],]/g
  const stack = [], members = []
  let token, comma, field
  while ((token = tokens.exec(text))) {
    const [raw, colon] = token
    const c = raw[0]
    if (c === '{' || c === '[') {
      if (stack.length >= 64) reject()
      stack.push(c === '{' ? new Set() : null)
    } else if (c === '}' || c === ']') stack.pop()
    else if (c === ',') {
      if (stack.length === 1) comma = token.index
    } else {
      const string = JSON.parse(colon ? raw.slice(0, -colon.length) : raw)
      if (!string.isWellFormed()) reject()
      if (colon) {
        const keys = stack.at(-1)
        if (keys.has(string)) reject()
        keys.add(string)
        if (stack.length === 1) {
          const member = { start:token.index, comma, colon, value:tokens.lastIndex }
          members.push(member)
          if (string === setting.name) field = member
        }
      } else if (field?.value === token.index) field.end = tokens.lastIndex
    }
  }
  if (field && setting === retention) field.end = daysEnd(text, field.value)
  if (present && !field?.end) reject()
  return { text, members, field, current }
}

export function readSettings(bytes) {
  return { model:inspect(bytes, model).current }
}

export function changeModel(bytes, desired) {
  return change(bytes, desired, model)
}

export function readRetention(bytes) {
  return inspect(bytes, retention).current
}

export function changeRetention(bytes, desired) {
  return change(bytes, desired, retention)
}

function change(bytes, desired, setting) {
  if (desired !== null && !setting.valid(desired)) reject()
  const { text, members, field, current } = inspect(bytes, setting)
  const open = text.indexOf('{') + 1
  function replace(start, end, replacement = '') {
    const out = Buffer.from(text.slice(0, start) + replacement + text.slice(end))
    if (out.length > limit) reject()
    return out
  }
  if (current === desired) return Buffer.from(text)
  const key = JSON.stringify(setting.name)
  const quoted = JSON.stringify(desired)
  const [first, second] = members
  if (field) {
    if (desired !== null) return replace(field.value, field.end, quoted)
    if (field !== first) return replace(field.comma, field.end)
    if (second) return replace(field.start, second.start)
    return replace(open, field.end)
  }
  if (first) {
    const gap = second ? text.slice(second.comma + 1, second.start) : text.slice(open, first.start)
    return replace(first.start, first.start, key + first.colon + quoted + ',' + gap)
  }
  const space = text.slice(open, text.lastIndexOf('}'))
  const line = space.match(/(\r\n|\r|\n)([ \t]*)$/)
  const indent = line ? line[1] + line[2] + '  ' : space
  return replace(open, open, indent + key + (space ? ': ' : ':') + quoted)
}
