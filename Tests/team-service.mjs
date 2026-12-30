// Private, ephemeral loopback fixture for TeamJourney168. Keep bodies and codes out of logs.
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {once} from 'node:events'
import {createServer} from 'node:http'

const now=Date.now()
const day=n=>new Date(now+n*86400000).toISOString().slice(0,10)
const audit={discoveries:0,logins:0,grants:0,uploads:0,revoked:0,valid:true}
const send=(res,value,code=200)=>res.writeHead(code,{
  'Content-Type':'application/json','Cache-Control':'no-store',Connection:'close'
}).end(JSON.stringify(value))
let redirect,challenge,first
const received=new Map()

function validateUpload(body) {
  // Check the entire envelope independently of the sender, including every key.
  const {resource,scopeSpans}=body.resourceSpans[0]
  const device=resource.attributes[0].value.stringValue
  const {traceId,spanId}=scopeSpans[0].spans[0]
  assert.match(device,/^[0-9a-f]{16}$/)
  assert.match(traceId,/^[0-9a-f]{32}$/)
  assert.match(spanId,/^[0-9a-f]{16}$/)
  // Initial send, explicit history, exact replay of initial send, then only
  // the previously unsent recent day. The history end date must never arrive.
  const offset=[-2,-10,-2,-3][audit.uploads]
  assert.ok(offset)
  if (first) assert.equal(device,first.resourceSpans[0].resource.attributes[0].value.stringValue)
  if (audit.uploads===2) assert.deepEqual(body,first)
  else {
    for (const prior of received.values()) {
      assert.notEqual(traceId,prior.traceId)
      assert.notEqual(spanId,prior.spanId)
    }
    received.set(offset,{traceId,spanId})
  }
  const start=BigInt(Date.parse(day(offset)+'T00:00:00Z'))*1000000n
  const count=offset===-2?2:1
  const expected={'ai.total_tokens':1000*count,'ai.input_tokens':650*count,'ai.output_tokens':200*count,
    'ai.cache_read_tokens':100*count,'ai.cache_write_tokens':50*count,'ai.unclassified_tokens':0,
    'ai.record_count':count,'ai.call_count':count}
  const attributes=Object.entries(expected).map(([key,n])=>({key,value:{intValue:String(n)}}))
  const span={traceId,spanId,name:'token-preview/daily',startTimeUnixNano:String(start),
    endTimeUnixNano:String(start+1000000n),attributes}
  assert.deepEqual(body,{resourceSpans:[{
    resource:{attributes:[{key:'codeburn.device_id',value:{stringValue:device}}]},
    scopeSpans:[{spans:[span]}]
  }]})
  first??=body
}

const server=createServer(async (req,res)=>{
  try {
    assert.equal(req.socket.remoteAddress,'127.0.0.1')
    const url=new URL(req.url,base)
    assert.equal(url.origin,base)
    const chunks=[]
    for await (const chunk of req) chunks.push(chunk)
    const body=Buffer.concat(chunks).toString('utf8')
    assert.doesNotMatch(req.url+body,/PRIVATE|codex|rollout|03:04:05|23:58:00/i)
    const form=Object.fromEntries(new URLSearchParams(body))
    switch (req.method+' '+url.pathname) {
      case 'GET /audit': return send(res,audit)
      case 'GET /team/.well-known/codeburn-export.json':
        audit.discoveries++
        return send(res,{version:1,issuer:base,client_id:'demo',scopes:['openid'],traces_path:'/v1/traces'})
      case 'GET /.well-known/openid-configuration':
        return send(res,{issuer:base,authorization_endpoint:base+'/authorize',token_endpoint:base+'/token',
          revocation_endpoint:base+'/revoke',scopes_supported:['openid','offline_access']})
      case 'GET /authorize': {
        const params=url.searchParams
        assert.equal(params.get('client_id'),'demo')
        assert.equal(params.get('response_type'),'code')
        assert.equal(params.get('scope'),'openid offline_access')
        assert.equal(params.get('code_challenge_method'),'S256')
        challenge=params.get('code_challenge')
        redirect=params.get('redirect_uri')
        assert.match(redirect,/^http:\/\/127\.0\.0\.1:1987[678]\/callback$/)
        assert.ok(params.get('state'))
        audit.logins++
        const callback=new URL(redirect)
        callback.search=new URLSearchParams({code:'sample-grant',state:params.get('state'),iss:base})
        return res.writeHead(302,{Location:callback.href,'Cache-Control':'no-store',Connection:'close'}).end()
      }
      case 'POST /token':
        assert.equal(form.code,'sample-grant')
        assert.equal(form.redirect_uri,redirect)
        assert.equal(form.grant_type,'authorization_code')
        assert.equal(createHash('sha256').update(form.code_verifier).digest('base64url'),challenge)
        audit.grants++
        return send(res,{access_token:'sample-access-'+audit.grants,refresh_token:'sample-refresh-'+audit.grants,
          token_type:'Bearer',expires_in:3600})
      case 'POST /team/v1/traces':
        assert.equal(req.headers.authorization,'Bearer sample-access-'+(audit.uploads+1))
        assert.equal(req.url,'/team/v1/traces')
        validateUpload(JSON.parse(body))
        audit.uploads++
        return send(res,{})
      case 'POST /revoke':
        assert.deepEqual(form,{client_id:'demo',
          token:(audit.revoked%2?'sample-access-':'sample-refresh-')+(1+Math.floor(audit.revoked/2)),
          token_type_hint:audit.revoked%2?'access_token':'refresh_token'})
        audit.revoked++
        return send(res,{})
      default: throw Error()
    }
  } catch {
    audit.valid=false
    send(res,{},400)
  }
})
server.listen(0,'127.0.0.1')
await once(server,'listening')
const base='http://127.0.0.1:'+server.address().port
console.log(JSON.stringify({base,date:day(-2),after:day(-1),earlier:day(-3),today:day(0),
  history:day(-10),boundary:day(-9),week:day(-7)}))
// Do not leave a listener behind if a failed assertion terminates the test runner.
setTimeout(()=>process.exit(1),60000).unref()
process.stdin.resume()
process.stdin.once('end',()=>{server.close();server.closeAllConnections()})
