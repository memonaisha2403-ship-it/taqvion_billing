// Authenticated endpoint (JWT verified here): create-order, verify, refund. Secrets come from Supabase secrets only.
import {createOrder,verifyPayment,refund,checkEnv} from '../_shared/core.ts';
import {makeDeps,envOnly,readText,log} from '../_shared/runtime.ts';
const CORS={'Access-Control-Allow-Origin':Deno.env.get('ALLOWED_ORIGIN')||'*','Access-Control-Allow-Headers':'authorization, x-client-info, apikey, content-type','Vary':'Origin'};
const out=(s:number,j:any)=>new Response(JSON.stringify(j),{status:s,headers:{...CORS,'Content-Type':'application/json','Cache-Control':'no-store','X-Content-Type-Options':'nosniff',...(j?.retryable?{'Retry-After':'30'}:{})}});
const BUSY={error:'Service temporarily unavailable. Please try again shortly.',retryable:true};
Deno.serve(async req=>{try{
 if(req.method==='OPTIONS')return new Response('ok',{headers:CORS});
 if(req.method!=='POST')return out(405,{error:'Method not allowed'});
 const bad=checkEnv(envOnly(),['SUPABASE_URL','SUPABASE_SERVICE_ROLE_KEY','RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);
 if(bad.length){log('config_invalid',bad);return out(500,{error:'Payment service is not configured'})}
 const tok=(req.headers.get('Authorization')||'').replace(/^Bearer\s+/i,'');
 if(!tok||tok.length>4096)return out(401,{error:'Not signed in'});
 const {d,admin}=makeDeps(8000);
 let user:{id:string}|null=null;
 try{const r=await admin.auth.getUser(tok);if(r.error&&(Number(r.error.status)>=500||/fetch|retryable|timeout|abort/i.test(String(r.error.name)+String(r.error.message))))return out(503,BUSY);user=r.data?.user||null}catch(e){log('auth_unreachable',e);return out(503,BUSY)}
 if(!user)return out(401,{error:'Not signed in'});
 const raw=await readText(req,16384);if(raw===null)return out(413,{error:'Request too large'});
 let b:any;try{b=JSON.parse(raw||'{}')}catch{return out(400,{error:'Invalid request'})}
 if(!b||typeof b!=='object'||Array.isArray(b))return out(400,{error:'Invalid request'});
 let r;
 if(b.action==='create-order')r=await createOrder({userId:user.id,planId:b.plan_id,months:b.months},d);
 else if(b.action==='verify')r=await verifyPayment({userId:user.id,order_id:b.order_id,payment_id:b.payment_id,signature:b.signature},d);
 else if(b.action==='refund')r=await refund({userId:user.id,paymentId:b.payment_id,amountPaise:b.amount_paise,reason:b.reason,requestId:b.request_id},d);
 else r={s:400,j:{error:'Invalid request'}};
 return out(r.s,r.j)
}catch(e){log('unhandled',e);return out(500,{error:'Unexpected error'})}});
