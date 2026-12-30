import { t as tr, UserError } from '../language.mjs'
// CodeBurn v1 public client. Tokens never leave this process except for the
// pinned token/revocation endpoints and the OTLP Authorization header.
import {createHash,randomBytes} from 'node:crypto'
import {createServer} from 'node:http'
import {once} from 'node:events'

export function check(condition,message=tr('团队服务返回的数据无效', 'The team service returned invalid data.'),reason) {
  if (!condition) throw new UserError(message,reason)
}
const random = () => randomBytes(32).toString('base64url')
const object = v => !!v && typeof v==='object' && !Array.isArray(v)

function endpoint(raw,base) {
  const message = tr('请使用不含账号、查询参数或片段的 HTTPS 地址', 'Use an HTTPS address without credentials, query parameters or fragments.')
  check(typeof raw==='string' && /^https?:\/\//.test(raw) && !/[\s\\?#@]/.test(raw),message,'url')
  const url = URL.parse(raw)
  check(url && !url.username && !url.password,message,'url')
  // Plain HTTP is only for an explicitly selected literal loopback deployment.
  const loopback = url.protocol==='http:' && url.hostname==='127.0.0.1'
  check(base?.protocol==='http:' ? url.origin===base.origin :
    url.protocol==='https:' || (!base && loopback),message,'url')
  return url
}

export async function request(url,signal,init={}) {
  check(process.env.NODE_TLS_REJECT_UNAUTHORIZED!=='0',tr('请先启用 TLS 证书验证', 'Enable TLS certificate verification first.'))
  const timeout=AbortSignal.timeout(15000)
  return fetch(url,{...init,redirect:'manual',cache:'no-store',signal:signal?AbortSignal.any([signal,timeout]):timeout})
}

export async function responseObject(response) {
  check(response.status===200 && /^application\/json(?:\s*;|$)/i.test(response.headers.get('content-type')??''))
  let length=0
  const parts=[]
  for await (const bytes of response.body) {
    check((length+=bytes.length)<=65536)
    parts.push(bytes)
  }
  const result=JSON.parse(Buffer.concat(parts).toString('utf8'))
  check(object(result))
  return result
}

export async function discover(raw,signal) {
  const base=endpoint(raw)
  const url=base.href.replace(/\/$/,'')
  const doc=await responseObject(await request(url+'/.well-known/codeburn-export.json',signal))
  const {version=1,client_id:client,scopes=['openid'],traces_path:path='/v1/traces',max_batch_size:max=1000}=doc
  check(version===1 && Number.isSafeInteger(max) && max>=1 && typeof client==='string' && /^[\x21-\x7e]{1,512}$/.test(client))
  check(Array.isArray(scopes) && scopes.includes('openid') && scopes.every(v=>typeof v==='string' && /^[\x21\x23-\x5b\x5d-\x7e]+$/.test(v)))
  check(typeof path==='string' && /^\/(?!\/)/.test(path) && !path.split('/').includes('..') && !/%/i.test(path))
  const traces=endpoint(url+path,base)
  check(traces.origin===base.origin && traces.href===url+path)
  const issuer=endpoint(doc.issuer,base).href.replace(/\/$/,'')
  const oidc=await responseObject(await request(issuer+'/.well-known/openid-configuration',signal))
  check(typeof oidc.issuer==='string' && oidc.issuer.replace(/\/$/,'')===issuer,tr('登录服务的签发方不匹配', 'The sign-in provider’s issuer doesn’t match.'),'login')
  check(!oidc.code_challenge_methods_supported || (Array.isArray(oidc.code_challenge_methods_supported) &&
    oidc.code_challenge_methods_supported.includes('S256'),'login'),tr('登录服务需要支持 PKCE S256', 'The sign-in provider must support PKCE S256.'),'login')
  if (Array.isArray(oidc.scopes_supported) && oidc.scopes_supported.includes('offline_access') && !scopes.includes('offline_access'))
    scopes.push('offline_access')
  return {url,issuer,client,scopes,traces:traces.href,max:Math.min(max,1000),
    authorize:endpoint(oidc.authorization_endpoint,base).href,token:endpoint(oidc.token_endpoint,base).href,
    revoke:oidc.revocation_endpoint===undefined?null:endpoint(oidc.revocation_endpoint,base).href}
}

// Wait for a single valid callback on the same registered ports as CodeBurn.
// A stale browser tab cannot complete or cancel another login.
async function authorize(service,signal,show) {
  const state=random(), verifier=random()
  let server
  for (const port of [19876,19877,19878]) {
    server=createServer()
    try {
      server.listen(port,'127.0.0.1')
      await once(server,'listening')
      break
    } catch (error) {
      if (error.code!=='EADDRINUSE' || port===19878) throw new UserError(tr('无法启用本机登录回调端口', 'Can’t open a local port for sign-in.'),'login')
    }
  }
  try {
    const origin='http://127.0.0.1:'+server.address().port
    const redirect=origin+'/callback'
    const url=new URL(service.authorize)
    url.search=new URLSearchParams({response_type:'code',client_id:service.client,scope:service.scopes.join(' '),
      redirect_uri:redirect,state,code_challenge_method:'S256',code_challenge:createHash('sha256').update(verifier).digest('base64url')})
    const waiting=AbortSignal.any([signal,AbortSignal.timeout(300000)])
    const result=await new Promise((resolve,reject)=>{
      const cancel=()=>reject(new UserError(tr('登录已取消或超时', 'Sign-in was canceled or timed out.'),'login'))
      if (waiting.aborted) return cancel()
      waiting.addEventListener('abort',cancel,{once:true})
      server.on('request',(req,res)=>{
        const callback=URL.parse(req.url,origin)
        const query=callback?.searchParams
        const valid=req.method==='GET' && req.headers.host===new URL(origin).host &&
          callback?.origin===origin && callback.pathname==='/callback' &&
          query.getAll('state').length===1 && query.get('state')===state &&
          (!query.has('iss') || (query.getAll('iss').length===1 && query.get('iss').replace(/\/$/,'')===service.issuer))
        const code=valid && !query.has('error') && query.getAll('code').length===1 && query.get('code')
        res.writeHead(code?200:400,{'Content-Type':'text/plain; charset=utf-8','Cache-Control':'no-store',
          'Referrer-Policy':'no-referrer',Connection:'close'})
        res.end(code?tr('已收到登录回调，请回到 Touken 查看结果。', 'Sign-in response received. Return to Touken to check the result.'):tr('登录回调无效。', 'Invalid sign-in response.'))
        if (!valid) return
        waiting.removeEventListener('abort',cancel)
        if (code) resolve(code)
        else reject(new UserError(tr('登录未获授权', 'Sign-in denied.'),'login'))
      })
      Promise.resolve(show(url.href)).catch(reject)
    })
    return {grant_type:'authorization_code',code:result,code_verifier:verifier,redirect_uri:redirect}
  } finally {
    server.close()
    server.closeAllConnections()
  }
}

export function credentials(service,signal,show) {
  let access,refresh,until=0
  return {
    async bearer() {
      if (access && Date.now()<until) return access
      check(!access || refresh,tr('授权已过期，请重新预览和登录', 'Authorization expired. Preview and sign in again.'),'login')
      const grant=refresh ? {grant_type:'refresh_token',refresh_token:refresh} : await authorize(service,signal,show)
      const response=await request(service.token,signal,{method:'POST',body:new URLSearchParams({client_id:service.client,...grant})})
      check(response.status===200,tr('登录或续期失败，请重新预览和登录', 'Couldn’t sign in or refresh authorization. Preview and sign in again.'),'login')
      const data=await responseObject(response)
      check(typeof data.access_token==='string' && /^[a-zA-Z0-9._~+/-]+=*$/.test(data.access_token) &&
        typeof data.token_type==='string' && data.token_type.toLowerCase()==='bearer')
      if (data.refresh_token!==undefined) {
        check(typeof data.refresh_token==='string' && data.refresh_token.length>0)
        refresh=data.refresh_token
      }
      const ttl=data.expires_in??300
      check(Number.isSafeInteger(ttl) && ttl>0)
      access=data.access_token
      until=Date.now()+Math.max(0,Math.min(ttl,86400)-30)*1000
      return access
    },
    async revoke(signal) {
      if (!refresh && !access) return 'none'
      if (!service.revoke) return 'unsupported'
      let success=true
      for (const [value,hint] of [[refresh,'refresh_token'],[access,'access_token']]) {
        if (!value) continue
        try {
          const response=await request(service.revoke,signal,{method:'POST',body:new URLSearchParams({
            token:value,token_type_hint:hint,client_id:service.client})})
          success &&= response.status===200
          await response.body?.cancel()
        } catch { success=false }
      }
      refresh=access=null
      return success?'accepted':'unconfirmed'
    }
  }
}
