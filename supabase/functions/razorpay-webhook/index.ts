// Public endpoint called by Razorpay. Deploy with --no-verify-jwt. Trust comes only from the HMAC signature of the raw body.
import {webhook,checkEnv} from '../_shared/core.ts';
import {makeDeps,envOnly,readText,log} from '../_shared/runtime.ts';
const H={'Content-Type':'application/json','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'};
Deno.serve(async req=>{try{
 if(req.method!=='POST')return new Response('{"error":"Method not allowed"}',{status:405,headers:H});
 const bad=checkEnv(envOnly(),['SUPABASE_URL','SUPABASE_SERVICE_ROLE_KEY','RAZORPAY_WEBHOOK_SECRET']);
 if(bad.length){log('config_invalid',bad);return new Response('{"error":"Webhook not configured"}',{status:500,headers:H})}
 const raw=await readText(req,262144);if(raw===null)return new Response('{"error":"Invalid request"}',{status:413,headers:H});
 const {d}=makeDeps(4000);   // Razorpay expects an answer within 5 seconds
 const r=await webhook({raw,sig:req.headers.get('x-razorpay-signature'),eventId:req.headers.get('x-razorpay-event-id')},d);
 return new Response(JSON.stringify(r.j),{status:r.s,headers:{...H,...(r.s===503?{'Retry-After':'30'}:{})}})
}catch(e){log('unhandled',e);return new Response('{"error":"Unexpected error"}',{status:500,headers:H})}});
