// Deno-only helpers shared by both functions: secret redaction, timeouts, bounded bodies.
import {createClient} from 'npm:@supabase/supabase-js@2';
import type {Deps} from './core.ts';
const SECRET_KEYS=['RAZORPAY_KEY_SECRET','RAZORPAY_WEBHOOK_SECRET','SUPABASE_SERVICE_ROLE_KEY'];
export function redact(x:unknown):string{let s=x instanceof Error?x.message:typeof x==='string'?x:JSON.stringify(x??'');for(const k of SECRET_KEYS){const v=Deno.env.get(k)||'';if(v.length>=8)s=s.split(v).join('[redacted]')}return s.slice(0,600)}
export const log=(ev:string,detail?:unknown)=>console.error(JSON.stringify({ev,detail:redact(detail)}));
export const envOnly=():Deps=>({env:k=>Deno.env.get(k)||'',rzp:async()=>({status:0,json:{}}),rpc:async()=>null});
export function makeDeps(ms:number):{d:Deps;admin:any}{
 const admin:any=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false},global:{fetch:(u:RequestInfo|URL,o?:RequestInit)=>fetch(u,{...o,signal:AbortSignal.timeout(ms)})}});
 const d:Deps={env:k=>Deno.env.get(k)||'',log,
  rzp:async(m,p,b,h)=>{try{const r=await fetch('https://api.razorpay.com/v1'+p,{method:m,signal:AbortSignal.timeout(ms),headers:{...(h||{}),Authorization:'Basic '+btoa(Deno.env.get('RAZORPAY_KEY_ID')+':'+Deno.env.get('RAZORPAY_KEY_SECRET')),'Content-Type':'application/json'},body:b?JSON.stringify(b):undefined});return{status:r.status,json:await r.json().catch(()=>({}))}}catch(e){log('razorpay_unreachable',e);return{status:0,json:{}}}},
  rpc:async(fn,a)=>{const {data,error}=await admin.rpc(fn,a);if(error)throw new Error(error.message);return data}};
 return{d,admin}}
export async function readText(req:Request,max:number):Promise<string|null>{const n=Number(req.headers.get('content-length')||0);if(n>max)return null;const t=await req.text();return t.length>max?null:t}
