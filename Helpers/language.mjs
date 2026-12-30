// Every process defaults to the system language. A dashboard request can override
// the display language without changing another request or the user's settings.
import { AsyncLocalStorage } from 'node:async_hooks'

const context = new AsyncLocalStorage()
const valid = choice => ['system', 'en', 'zh-Hans'].includes(choice)
function system() {
  const locale = process.env.LC_ALL || process.env.LC_MESSAGES || process.env.LANG ||
    Intl.DateTimeFormat().resolvedOptions().locale
  return /^zh(?:[-_.@]|$)/i.test(locale) ? 'zh-Hans' : 'en'
}
const device = system()
const resolve = choice => valid(choice) && choice !== 'system' ? choice : device
export function language() {
  return context.getStore() ?? resolve(process.env.TOUKEN_LANGUAGE)
}
export const isChinese = () => language() === 'zh-Hans'
export const t = (zh, en) => isChinese() ? zh : en
export const unit = (value, zh, one, many) => isChinese() ? zh : value === 1 ? one : many
export const formatLocale = () => isChinese() ? 'zh-CN' : 'en-US'
export function runWithLanguage(preference, fn) {
  return context.run(resolve(preference ?? process.env.TOUKEN_LANGUAGE), fn)
}
// Only explicit local messages can reach stderr. Never echo arbitrary errors
// from JSON, provider responses, supplied file paths, or command arguments.
export class UserError extends Error {
  constructor(message, reason) {
    super(message)
    this.reason = reason
  }
}
export function setLanguage(preference) {
  if (!valid(preference)) throw new UserError(t(
    '语言选项请填 system、en 或 zh-Hans。', 'Choose system, en or zh-Hans for --language.'))
  process.env.TOUKEN_LANGUAGE = preference
}
// Parse only a leading option. A command argument such as a project name
// must never accidentally turn into a global option.
export function commandArguments(args) {
  if (args[0] === '--language') {
    setLanguage(args[1])
    return args.slice(2)
  }
  if (args[0]?.startsWith('--language=')) {
    setLanguage(args[0].slice('--language='.length))
    return args.slice(1)
  }
  return args
}
