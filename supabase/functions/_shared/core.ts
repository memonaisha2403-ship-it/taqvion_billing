// Pure payment logic. Dependencies are injected so the same code runs in Supabase Edge (Deno) and in tests (Node).
export interface Deps{env:(k:string)=>string;rzp:(method:string,path:string,body?:unknown,headers?:Record<string,string>)=>Promise<{status:number;json:any}>;rpc:(fn:string,args:Record<string,unknown>)=>Promise<any>;log?:(ev:string,detail?:unknown)=>void}
export interface Out{s:number;j:any}
const enc=new TextEncoder();
export const RE={uuid:/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i,rzpId:/^[A-Za-z0-9_]{3,64}$/,sig:/^[0-9a-f]{64}$/,reqId:/^[A-Za-z0-9_-]{8,64}$/,evId:/^[A-Za-z0-9_.:-]{1,120}$/};
const hex=(b:ArrayBuffer)=>[...new Uint8Array(b)].map(x=>x.toString(16).padStart(2,'0')).join('');
export async function hmacHex(secret:string,msg:string):Promise<string>{const k=await crypto.subtle.importKey('raw',enc.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);return hex(await crypto.subtle.sign('HMAC',k,enc.encode(msg)))}
export async function sha256Hex(s:string):Promise<string>{return hex(await crypto.subtle.digest('SHA-256',enc.encode(s)))}
export function safeEq(a:string,b:string):boolean{if(typeof a!=='string'||typeof b!=='string'||a.length!==b.length)return false;let d=0;for(let i=0;i<a.length;i++)d|=a.charCodeAt(i)^b.charCodeAt(i);return d===0}
// ---- configuration: fail closed. Names of bad settings go to the server log only, never to the caller.
const RULES:Record<string,(v:string,g:(k:string)=>string)=>boolean>={
 RAZORPAY_KEY_ID:v=>/^rzp_(test|live)_[A-Za-z0-9]{6,}$/.test(v),
 RAZORPAY_KEY_SECRET:(v,g)=>/^\S{12,}$/.test(v)&&v!==g('RAZORPAY_KEY_ID'),
 RAZORPAY_WEBHOOK_SECRET:(v,g)=>/^\S{8,}$/.test(v)&&v!==g('RAZORPAY_KEY_SECRET'),
 SUPABASE_URL:v=>/^https?:\/\/\S+$/.test(v),
 SUPABASE_SERVICE_ROLE_KEY:v=>/^\S{20,}$/.test(v)};
export function checkEnv(d:Deps,need:string[]):string[]{return need.filter(k=>!(RULES[k]?RULES[k](d.env(k)||'',d.env):(d.env(k)||'').length>0))}
const NOCONF:Out={s:500,j:{error:'Payment service is not configured'}};
const cfg=(d:Deps,need:string[]):Out|null=>{const bad=checkEnv(d,need);if(!bad.length)return null;d.log?.('config_invalid',bad);return NOCONF};
// ---- errors: only these business messages are ever shown. Anything else is logged and replaced by a generic retryable error.
const BIZ:Array<[string,number,string]>=[['Invalid months',400,'Invalid number of months'],['No client business',403,'This account cannot make payments'],['Account deactivated',403,'This account is deactivated'],['Plan not available',400,'The selected plan is not available'],['Invalid amount',400,'Invalid amount'],['RATE_LIMIT',429,'Too many payment attempts. Please wait a few minutes and try again.'],['Forbidden',403,'Not allowed'],['Invalid request id',400,'Invalid refund request']];
function fail(e:unknown,d:Deps):Out{const m=String((e as any)?.message??e);for(const [k,s,p] of BIZ)if(m.includes(k))return{s,j:{error:p}};d.log?.('infrastructure_error',m);return{s:503,j:{error:'Service temporarily unavailable. Please try again shortly.',retryable:true}}}
const clean=(s:unknown,n:number)=>typeof s==='string'?s.replace(/[\u0000-\u001f\u007f<>]/g,' ').trim().slice(0,n):'';
const BAD:Out={s:400,j:{error:'Invalid request'}};
// ---- create order
export async function createOrder(i:{userId:string;planId:string;months:number},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!RE.uuid.test(String(i?.userId))||!RE.uuid.test(String(i?.planId)))return BAD;
 const m=i.months;if(typeof m!=='number'||!Number.isInteger(m)||m<1||m>24)return{s:400,j:{error:'Invalid number of months'}};
 try{
  const o=await d.rpc('rzp_prepare_order',{p_user:i.userId,p_plan:i.planId,p_months:m});
  const r=await d.rzp('POST','/orders',{amount:o.amount_paise,currency:'INR',receipt:String(o.order_pk).slice(0,40),payment_capture:true,notes:{order_pk:o.order_pk,business_id:o.business_id}});
  const good=r.status===200&&typeof r.json?.id==='string'&&RE.rzpId.test(r.json.id)&&Number(r.json.amount)===Number(o.amount_paise)&&r.json.currency==='INR';
  if(!good){d.log?.('razorpay_order_rejected',{status:r.status});await d.rpc('rzp_fail_order',{p_order:o.order_pk,p_reason:'Razorpay order creation failed'}).catch(()=>{});return{s:502,j:{error:'Payment provider unavailable. Please try again.',retryable:true}}}
  await d.rpc('rzp_attach_order',{p_order:o.order_pk,p_rzp:r.json.id});
  return{s:200,j:{key_id:d.env('RAZORPAY_KEY_ID'),order_id:r.json.id,amount:o.amount_paise,currency:'INR',business:o.business_name}}
 }catch(e){return fail(e,d)}}
// ---- verify (browser return path)
export async function verifyPayment(i:{userId:string;order_id:string;payment_id:string;signature:string},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 const bad:Out={s:400,j:{verified:false,error:'Invalid payment details'}};
 if(!RE.uuid.test(String(i?.userId))||typeof i.order_id!=='string'||typeof i.payment_id!=='string'||typeof i.signature!=='string')return bad;
 const sig=i.signature.trim().toLowerCase();
 if(!RE.rzpId.test(i.order_id)||!RE.rzpId.test(i.payment_id)||!RE.sig.test(sig))return bad;
 const exp=await hmacHex(d.env('RAZORPAY_KEY_SECRET'),i.order_id+'|'+i.payment_id);
 if(!safeEq(exp,sig)){d.log?.('signature_mismatch',{order:i.order_id});return{s:400,j:{verified:false,error:'Payment signature is not valid'}}}
 try{
  const o=await d.rpc('rzp_order_for_user',{p_user:i.userId,p_rzp:i.order_id});
  if(!o)return{s:403,j:{verified:false,error:'Order not found for this account'}};
  const p=await d.rzp('GET','/payments/'+encodeURIComponent(i.payment_id));
  if(p.status===400||p.status===404)return{s:400,j:{verified:false,error:'Payment not found at Razorpay'}};
  if(p.status!==200){d.log?.('razorpay_lookup_failed',{status:p.status});return{s:202,j:{verified:false,pending:true,error:'Could not confirm with Razorpay yet'}}}
  const x=p.json||{};
  if(x.order_id!==i.order_id||Number(x.amount)!==Number(o.amount_paise)||x.currency!=='INR')return{s:400,j:{verified:false,error:'Payment does not match the order'}};
  if(x.status==='failed')return{s:400,j:{verified:false,error:'Payment failed'}};
  if(x.status!=='captured')return{s:202,j:{verified:false,pending:true,status:clean(x.status,20)}};
  const r=await d.rpc('apply_payment',{p_order:i.order_id,p_payment:i.payment_id,p_amount:Number(x.amount),p_method:clean(x.method,20)||null});
  const ok=r.status==='applied'||r.status==='duplicate';
  return{s:200,j:{verified:ok,...r,...(ok?{}:{error:'Payment received but could not be applied. Please contact support with your payment id.'})}}
 }catch(e){return fail(e,d)}}
// ---- webhook (Razorpay to us)
const EVENTS=['payment.captured','order.paid','payment.failed','refund.created','refund.processed','refund.failed'];
const okPay=(p:any)=>!!p&&RE.rzpId.test(String(p.id))&&RE.rzpId.test(String(p.order_id))&&Number.isInteger(p.amount)&&p.amount>0;
const okRf=(r:any)=>!!r&&RE.rzpId.test(String(r.id))&&RE.rzpId.test(String(r.payment_id))&&Number.isInteger(r.amount)&&r.amount>0;
export async function webhook(i:{raw:string;sig:string|null;eventId:string|null},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_WEBHOOK_SECRET']);if(c)return c;
 if(typeof i.raw!=='string'||!i.raw.length||i.raw.length>262144)return{s:413,j:{error:'Invalid request'}};
 const sig=String(i.sig||'').trim().toLowerCase();
 if(!RE.sig.test(sig)||!safeEq(await hmacHex(d.env('RAZORPAY_WEBHOOK_SECRET'),i.raw),sig)){d.log?.('webhook_bad_signature');return{s:401,j:{error:'Invalid signature'}}}
 let ev:any;try{ev=JSON.parse(i.raw)}catch{return BAD}
 if(!ev||typeof ev.event!=='string')return BAD;
 if(!EVENTS.includes(ev.event))return{s:200,j:{status:'ignored'}};
 const eid=i.eventId&&RE.evId.test(i.eventId)?i.eventId:'body-'+await sha256Hex(i.raw);
 const pay=ev.payload?.payment?.entity,rf=ev.payload?.refund?.entity;
 let claimed=false;
 try{
  // only identifiers and amounts are stored, never customer contact details
  const c2=await d.rpc('rzp_claim_event',{p_id:eid,p_type:ev.event,p_payload:{event:ev.event,payment:pay?.id,order:pay?.order_id,refund:rf?.id,amount:pay?.amount??rf?.amount}});
  if(c2==='done')return{s:200,j:{status:'duplicate'}};
  if(c2==='busy')return{s:409,j:{status:'in_progress'}};
  claimed=true;let r:any={status:'ignored'};
  const bad=async(why:string)=>{await d.rpc('rzp_audit',{p_user:null,p_action:'webhook_invalid_payload',p_detail:{event:ev.event,event_id:eid,why}});return{status:'invalid_payload'}};
  if(ev.event==='payment.captured'||ev.event==='order.paid'){
   if(!okPay(pay)||pay.currency!=='INR')r=await bad('payment fields');
   else if(pay.status==='captured')r=await d.rpc('apply_payment',{p_order:pay.order_id,p_payment:pay.id,p_amount:pay.amount,p_method:clean(pay.method,20)||null});
  }else if(ev.event==='payment.failed'){
   if(!okPay(pay))r=await bad('payment fields');
   else r=await d.rpc('rzp_record_failure',{p_order:pay.order_id,p_payment:pay.id,p_amount:pay.amount,p_reason:clean(pay.error_description,200)||'Payment failed'});
  }else{
   if(!okRf(rf))r=await bad('refund fields');
   else{const rid=RE.reqId.test(String(rf.notes?.request_id))?String(rf.notes.request_id):null;
    r=await d.rpc('apply_refund',{p_payment:rf.payment_id,p_refund:rf.id,p_amount:rf.amount,p_status:ev.event==='refund.processed'?'processed':ev.event==='refund.failed'?'failed':'pending',p_reason:clean(rf.notes?.reason,200)||null,p_request:rid})}
  }
  await d.rpc('rzp_finish_event',{p_id:eid});
  return{s:200,j:{status:'processed',result:r.status}}
 }catch(e){if(claimed)await d.rpc('rzp_release_event',{p_id:eid}).catch(()=>{});return fail(e,d)}}
// ---- refund (Founder only). Reserve, then call Razorpay with a stable idempotency key, then finish. Safe to retry.
export async function refund(i:{userId:string;paymentId:string;amountPaise?:number|null;reason?:string;requestId?:string|null},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!RE.uuid.test(String(i?.userId)))return BAD;
 try{
  if(!(await d.rpc('rzp_is_founder',{p_user:i.userId}))){await d.rpc('rzp_audit',{p_user:i.userId,p_action:'refund_denied',p_detail:{payment:clean(i.paymentId,64)}}).catch(()=>{});return{s:403,j:{error:'Founder only'}}}
  if(typeof i.paymentId!=='string'||!RE.rzpId.test(i.paymentId))return{s:400,j:{error:'Invalid payment id'}};
  if(i.requestId!=null&&(typeof i.requestId!=='string'||!RE.reqId.test(i.requestId)))return{s:400,j:{error:'Invalid refund request'}};
  const reason=clean(i.reason,200)||'Founder refund';
  let amt:number;
  if(i.amountPaise==null){
   if(i.requestId)return{s:400,j:{error:'Amount is required when a request id is given'}};
   const p=await d.rpc('rzp_payment_info',{p_payment:i.paymentId});if(!p)return{s:404,j:{error:'Payment not found'}};
   amt=Number(p.amount_paise)-Number(p.refunded_paise)-Number(p.pending_paise||0)
  }else amt=i.amountPaise as number;
  if(typeof amt!=='number'||!Number.isInteger(amt)||amt<=0||amt>1e11)return{s:400,j:{error:'Invalid refund amount'}};
  let rid=i.requestId||null;
  if(!rid){const p=await d.rpc('rzp_payment_info',{p_payment:i.paymentId});if(!p)return{s:404,j:{error:'Payment not found'}};rid='auto-'+(await sha256Hex(`${i.paymentId}|${amt}|${p.refund_count||0}`)).slice(0,32)}
  const b=await d.rpc('rzp_refund_begin',{p_user:i.userId,p_payment:i.paymentId,p_amount:amt,p_request:rid,p_reason:reason});
  if(b.state==='no_payment')return{s:404,j:{error:'Payment not found'}};
  if(b.state==='invalid_amount')return{s:400,j:{error:'Invalid refund amount (at most '+Number(b.left)+' paise can still be refunded)'}};
  if(b.state==='existing'){
   if(b.refund_status==='pending'||b.refund_status==='processed')return{s:200,j:{refund_id:b.razorpay_refund_id,status:b.refund_status,replay:true,request_id:rid}};
   if(b.refund_status==='failed')return{s:409,j:{error:'This refund request already failed. Start a new refund.'}};
  }
  const r=await d.rzp('POST','/payments/'+encodeURIComponent(i.paymentId)+'/refund',{amount:amt,notes:{request_id:rid,reason}},{'X-Refund-Idempotency':'tq-'+rid});
  if(r.status===200&&typeof r.json?.id==='string'&&RE.rzpId.test(r.json.id)&&r.json.status!=='failed'){
   const st=r.json.status==='processed'?'processed':'pending';
   const f=await d.rpc('rzp_refund_finish',{p_request:rid,p_refund:r.json.id,p_status:st});
   return{s:200,j:{refund_id:r.json.id,status:st,result:f.status,request_id:rid}}}
  if(r.status===0||r.status===429||r.status>=500){d.log?.('refund_unconfirmed',{status:r.status});return{s:202,j:{status:'unknown',retryable:true,request_id:rid,error:'Razorpay did not confirm the refund. Retry the same request; it cannot cause a double refund.'}}}
  await d.rpc('rzp_refund_abort',{p_request:rid,p_reason:'Razorpay rejected ('+r.status+')'});
  return{s:502,j:{error:'Razorpay rejected the refund',code:clean(r.json?.error?.code,40)||undefined}}
 }catch(e){return fail(e,d)}}
