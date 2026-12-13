// Deno-only wrapper for the seller-razorpay-* functions: secret redaction, timeouts, bounded bodies, JWT login check.
import {createClient} from 'npm:@supabase/supabase-js@2';
import type {Deps,Out} from './core.ts';
import {checkEnv} from './seller_core.ts';
const SECRETS=['RAZORPAY_KEY_SECRET','RAZORPAY_WEBHOOK_SECRET','RAZORPAY_SELLER_WEBHOOK_SECRET','SUPABASE_SERVICE_ROLE_KEY'];
export function redact(x:unknown):string{let s=x instanceof Error?x.message:typeof x==='string'?x:JSON.stringify(x??'');for(const k of SECRETS){const v=Deno.env.get(k)||'';if(v.length>=8)s=s.split(v).join('[redacted]')}return s.slice(0,600)}
export const log=(ev:string,detail?:unknown)=>console.error(JSON.stringify({ev,detail:redact(detail)}));   // callers never pass request bodies
const envOnly=():Deps=>({env:k=>Deno.env.get(k)||'',rzp:async()=>({status:0,json:{}}),rpc:async()=>null});
function makeDeps(ms:number):{d:Deps;admin:any}{
 const admin:any=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false},global:{fetch:(u:RequestInfo|URL,o?:RequestInit)=>fetch(u,{...o,signal:AbortSignal.timeout(ms)})}});
 const d:Deps={env:k=>Deno.env.get(k)||'',log,
  rzp:async(m,p,b,h)=>{try{const r=await fetch('https://api.razorpay.com'+p,{method:m,signal:AbortSignal.timeout(ms),headers:{...(h||{}),Authorization:'Basic '+btoa(Deno.env.get('RAZORPAY_KEY_ID')+':'+Deno.env.get('RAZORPAY_KEY_SECRET')),'Content-Type':'application/json'},body:b?JSON.stringify(b):undefined});return{status:r.status,json:await r.json().catch(()=>({}))}}catch(e){log('razorpay_unreachable',e);return{status:0,json:{}}}},
  rpc:async(fn,a)=>{const {data,error}=await admin.rpc(fn,a);if(error)throw new Error(error.message);return data}};
 return{d,admin}}
async function readText(req:Request,max:number):Promise<string|null>{const n=Number(req.headers.get('content-length')||0);if(n>max)return null;const t=await req.text();return t.length>max?null:t}
const CORS={'Access-Control-Allow-Origin':Deno.env.get('ALLOWED_ORIGIN')||'*','Access-Control-Allow-Headers':'authorization, x-client-info, apikey, content-type','Vary':'Origin'};
const out=(s:number,j:any)=>new Response(JSON.stringify(j),{status:s,headers:{...CORS,'Content-Type':'application/json','Cache-Control':'no-store','X-Content-Type-Options':'nosniff',...(j?.retryable||s===503?{'Retry-After':'30'}:{})}});
const BUSY={error:'Service temporarily unavailable. Please try again shortly.',retryable:true};
export function serveAuthed(fn:(user:{id:string},body:any,d:Deps)=>Promise<Out>,ms=8000){Deno.serve(async req=>{try{
 if(req.method==='OPTIONS')return new Response('ok',{headers:CORS});
 if(req.method!=='POST')return out(405,{error:'Method not allowed'});
 const bad=checkEnv(envOnly(),['SUPABASE_URL','SUPABASE_SERVICE_ROLE_KEY','RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);
 if(bad.length){log('config_invalid',bad);return out(500,{error:'Payment service is not configured'})}
 const tok=(req.headers.get('Authorization')||'').replace(/^Bearer\s+/i,'');
 if(!tok||tok.length>4096)return out(401,{error:'Not signed in'});
 const {d,admin}=makeDeps(ms);
 let user:{id:string}|null=null;
 try{const r=await admin.auth.getUser(tok);if(r.error&&(Number(r.error.status)>=500||/fetch|retryable|timeout|abort/i.test(String(r.error.name)+String(r.error.message))))return out(503,BUSY);user=r.data?.user||null}catch(e){log('auth_unreachable',e);return out(503,BUSY)}
 if(!user)return out(401,{error:'Not signed in'});
 const raw=await readText(req,16384);if(raw===null)return out(413,{error:'Request too large'});
 let b:any;try{b=JSON.parse(raw||'{}')}catch{return out(400,{error:'Invalid request'})}
 if(!b||typeof b!=='object'||Array.isArray(b))return out(400,{error:'Invalid request'});
 const r=await fn(user,b,d);return out(r.s,r.j)
}catch(e){log('unhandled',e);return out(500,{error:'Unexpected error'})}})}
export function serveWebhook(fn:(i:{raw:string;sig:string|null;eventId:string|null},d:Deps)=>Promise<Out>){Deno.serve(async req=>{const H={'Content-Type':'application/json','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'};try{
 if(req.method!=='POST')return new Response('{"error":"Method not allowed"}',{status:405,headers:H});
 const bad=checkEnv(envOnly(),['SUPABASE_URL','SUPABASE_SERVICE_ROLE_KEY','RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET','RAZORPAY_SELLER_WEBHOOK_SECRET']);
 if(bad.length){log('config_invalid',bad);return new Response('{"error":"Webhook not configured"}',{status:500,headers:H})}
 const raw=await readText(req,262144);if(raw===null)return new Response('{"error":"Invalid request"}',{status:413,headers:H});
 const {d}=makeDeps(4000);
 const r=await fn({raw,sig:req.headers.get('x-razorpay-signature'),eventId:req.headers.get('x-razorpay-event-id')},d);
 return new Response(JSON.stringify(r.j),{status:r.s,headers:{...H,...(r.s===503?{'Retry-After':'30'}:{})}})
}catch(e){log('unhandled',e);return new Response('{"error":"Unexpected error"}',{status:500,headers:H})}})}
