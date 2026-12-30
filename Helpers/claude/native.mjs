// Private entry point shipped with the macOS app. Only whitelisted state
// codes and the minimum values for the requested operation cross the pipe.
import { quotaConfiguration } from './index.mjs'

function request([action,confirm,...extra]) {
  if (Number(process.versions.node.split('.')[0]) < 24 || !import.meta.main) return {state:'runtime'}
  if (extra.length || !['status','preview','apply','undo'].includes(action) ||
      (['status','preview'].includes(action) && confirm)) return {state:'invalid'}
  try { return quotaConfiguration(action,confirm) }
  catch (error) {
    const known = ['invalidSettings','busy','conflict','changed','barrier','custom','restricted']
    return {state:known.includes(error?.state) ? error.state : 'unsafe'}
  }
}

console.log(JSON.stringify(request(process.argv.slice(2))))
