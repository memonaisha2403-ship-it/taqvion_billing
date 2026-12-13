// Multi-seller Razorpay Route logic. Pure and dependency-injected: runs in Supabase Edge (Deno) and in Node tests.
// Security rules enforced here: the seller comes from the login, the amount from the ERP invoice, the recipient account from our own
// database. Nothing the browser sends can name a seller account or an amount. PAN and bank details are forwarded to Razorpay and never stored or logged.
import {RE as BASE,hmacHex,sha256Hex,safeEq} from './core.ts';
import type {Deps,Out} from './core.ts';
export type {Deps,Out};
export {safeEq,hmacHex,sha256Hex};
export const R={...BASE,pan:/^[A-Z]{5}[0-9]{4}[A-Z]$/,ifsc:/^[A-Z]{4}0[A-Z0-9]{6}$/,acct:/^[0-9]{5,20}$/,vpa:/^[A-Za-z0-9._-]{2,64}@[A-Za-z0-9]{2,32}$/,phone:/^\+?[0-9]{8,15}$/,email:/^[^\s@<>]{1,64}@[^\s@<>]{1,200}\.[^\s@<>]{2,24}$/,gst:/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]Z[0-9A-Z]$/,name:/^[A-Za-z0-9 .,&'()\/-]{4,200}$/,benef:/^[A-Za-z0-9 .,&'()\/-]{2,100}$/,idem:/^[A-Za-z0-9_-]{8,64}$/};
const BTYPES=['individual','proprietorship','partnership','private_limited','public_limited','llp','trust','society'];   // verify against Razorpay's current business_type list before go-live
const RULES:Record<string,(v:string,g:(k:string)=>string)=>boolean>={
 RAZORPAY_KEY_ID:v=>/^rzp_(test|live)_[A-Za-z0-9]{6,}$/.test(v),
 RAZORPAY_KEY_SECRET:(v,g)=>/^\S{12,}$/.test(v)&&v!==g('RAZORPAY_KEY_ID'),
 RAZORPAY_SELLER_WEBHOOK_SECRET:(v,g)=>/^\S{16,}$/.test(v)&&v!==g('RAZORPAY_KEY_SECRET')&&v!==g('RAZORPAY_WEBHOOK_SECRET'),
 SUPABASE_URL:v=>/^https?:\/\/\S+$/.test(v),SUPABASE_SERVICE_ROLE_KEY:v=>/^\S{20,}$/.test(v)};
export function checkEnv(d:Deps,need:string[]):string[]{return need.filter(k=>!(RULES[k]?RULES[k](d.env(k)||'',d.env):(d.env(k)||'').length>0))}
const NOCONF:Out={s:500,j:{error:'Payment service is not configured'}};
const cfg=(d:Deps,need:string[]):Out|null=>{const bad=checkEnv(d,need);if(!bad.length)return null;d.log?.('config_invalid',bad);return NOCONF};
const BIZ:Array<[string,number,string]>=[['NOT_CONNECTED',409,'Connect your Razorpay account first'],['ACCOUNT_NOT_ACTIVE',409,'Your Razorpay account is not activated yet'],['PAYMENTS_DISABLED',409,'Razorpay payments are switched off in your settings'],['INVOICE_NOT_FOUND',404,'Invoice not found'],['INVOICE_NOT_PAYABLE',409,'This invoice has no payable balance'],['AMOUNT_TOO_SMALL',400,'The minimum online payment is Rs 1.00'],['OPEN_ORDER_EXISTS',409,'A payment for this invoice is already in progress. Finish it or wait 30 minutes.'],['RATE_LIMIT',429,'Too many attempts. Please wait a few minutes and try again.'],['ALREADY_CONNECTED',409,'A Razorpay account is already connected'],['No client business',403,'This account cannot take payments'],['Account inactive',403,'Your subscription is not active'],['NOT_YOUR_TRANSACTION',404,'Transaction not found'],['Invalid request id',400,'Invalid refund request']];
function fail(e:unknown,d:Deps):Out{const m=String((e as any)?.message??e);for(const [k,s,p] of BIZ)if(m.includes(k))return{s,j:{error:p}};d.log?.('infrastructure_error',m);return{s:503,j:{error:'Service temporarily unavailable. Please try again shortly.',retryable:true}}}
const clean=(s:unknown,n:number)=>typeof s==='string'?s.replace(/[\u0000-\u001f\u007f<>]/g,' ').trim().slice(0,n):'';
const safeDesc=(x:unknown)=>clean(String(x??'').replace(/\d{6,}/g,'***'),160);   // never echo long digit runs (account numbers, PAN fragments)
const BAD:Out={s:400,j:{error:'Invalid request'}};
const NOTYET:Out={s:202,j:{retryable:true,error:'Razorpay did not confirm yet. Retry with the same details; nothing is duplicated.'}};
const itemsOf=(j:any):any[]=>Array.isArray(j?.items)?j.items:Array.isArray(j)?j:j?.id?[j]:[];
const iso=(s:unknown)=>typeof s==='number'&&s>0?new Date(s*1000).toISOString():null;
function reqs(x:any):any[]{const a=x?.requirements||x?.data?.requirements||[];return Array.isArray(a)?a.slice(0,20).map((r:any)=>({field:clean(r?.field_reference,80),reason:clean(r?.reason_code,60),detail:safeDesc(r?.description)})):[]}
// ---------- onboarding (Razorpay composite linked-account API)
function validateForm(f:any):any|string{
 if(!f||typeof f!=='object'||Array.isArray(f))return 'Invalid request';
 const s=(v:unknown)=>typeof v==='string'?v.trim():'';
 const bt=s(f.business_type);if(!BTYPES.includes(bt))return 'Choose a valid business type';
 const name=s(f.legal_business_name);if(!R.name.test(name))return 'Enter the legal business name (4 to 200 characters)';
 const email=s(f.email);if(!R.email.test(email))return 'Enter a valid email address';
 const phone=s(f.phone).replace(/[\s-]/g,'');if(!R.phone.test(phone))return 'Enter a valid phone number';
 const pan=s(f.pan).toUpperCase();if(pan?!R.pan.test(pan):bt!=='individual')return 'Enter a valid PAN';
 const gst=s(f.gst).toUpperCase();if(gst&&!R.gst.test(gst))return 'Enter a valid GSTIN';
 if(f.tnc_accepted!==true)return 'You must accept the Razorpay terms to connect';
 const st=f.settlement;if(!st||typeof st!=='object')return 'Enter your settlement details';
 const method=s(st.method),bn=s(st.beneficiary_name);if(!R.benef.test(bn))return 'Enter the beneficiary name exactly as on your bank account';
 let settlement:any;
 if(method==='bank_account'){const a=s(st.account_number).replace(/\s/g,''),i=s(st.ifsc).toUpperCase();if(!R.acct.test(a))return 'Enter a valid bank account number';if(!R.ifsc.test(i))return 'Enter a valid IFSC code';settlement={method,account_number:a,ifsc:i,beneficiary_name:bn}}
 else if(method==='upi'){const v=s(st.vpa);if(!R.vpa.test(v))return 'Enter a valid UPI id';settlement={method,vpa:v,beneficiary_name:bn}}
 else return 'Choose a settlement method';
 return{business_type:bt,legal_business_name:name,email,phone,pan,gst,settlement}}
export async function onboard(i:{userId:string;form:any},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!R.uuid.test(String(i?.userId)))return BAD;
 const f=validateForm(i.form);if(typeof f==='string')return{s:400,j:{error:f}};
 try{
  const st=await d.rpc('sp_onboarding_start',{p_user:i.userId,p_idem:crypto.randomUUID(),p_summary:{business_type:f.business_type,method:f.settlement.method,has_gst:!!f.gst}});
  const sa=f.settlement.method==='bank_account'?{method:'bank_account',bank_account:{account_number:f.settlement.account_number,beneficiary_name:f.settlement.beneficiary_name,code_type:'ifsc',code:f.settlement.ifsc,currency:'INR',is_default:true}}:{method:'upi',upi:{vpa:f.settlement.vpa,beneficiary_name:f.settlement.beneficiary_name,currency:'INR',is_default:true}};
  const body:any={type:'route',tnc_accepted:true,reference_id:st.reference_id,legal_business_name:f.legal_business_name,business_type:f.business_type,email:f.email,phone:f.phone,notes:{tq_ref:st.reference_id},settlement_accounts:[sa]};
  if(f.pan)body.legal_info={pan:f.pan,...(f.gst?{gst:f.gst}:{})};
  const r=await d.rzp('POST','/v2/accounts',body,{'Idempotency-Key':st.idem});
  const j=r.json||{};
  if((r.status===200||r.status===201)&&typeof j.id==='string'&&R.rzpId.test(j.id)){
   const sac=j.product_config?.active_configuration?.settlement_accounts?.[0];
   const hint=f.settlement.method==='bank_account'?'XXXX'+f.settlement.account_number.slice(-4):f.settlement.vpa.slice(0,2)+'***@'+f.settlement.vpa.split('@')[1];
   const o=await d.rpc('sp_onboarding_finish',{p_attempt:st.attempt,p_rzp:j.id,p_status:clean(j.status,30)||'created',p_product:clean(j.product_config?.id,60)||null,p_activation:clean(j.product_config?.activation_status,30)||null,p_verification:clean(sac?.verification_status,30)||null,p_method:f.settlement.method,p_hint:hint,p_ifsc:f.settlement.ifsc||null,p_name:f.legal_business_name,p_btype:f.business_type,p_email:f.email});
   return{s:200,j:{connected:true,status:o.account_status,message:'Submitted to Razorpay. Payments stay off until Razorpay activates your account.'}}}
  if(r.status===409){await d.rpc('sp_onboarding_fail',{p_attempt:st.attempt,p_code:'CONFLICT',p_message:'conflict'});return{s:409,j:{error:'Razorpay already has an account with these details, or an earlier attempt is still being confirmed. Please contact TAQVION support.'}}}
  if(r.status===400||r.status===422){const msg=safeDesc(j.error?.description)||'The details were not accepted';await d.rpc('sp_onboarding_fail',{p_attempt:st.attempt,p_code:clean(j.error?.reason||'REJECTED',60),p_message:msg});return{s:400,j:{error:'Razorpay did not accept the details: '+msg,field:clean(j.error?.field,60)||undefined}}}
  if(r.status===401||r.status===403){d.log?.('razorpay_platform_error',{status:r.status});await d.rpc('sp_onboarding_fail',{p_attempt:st.attempt,p_code:'PLATFORM',p_message:'platform'});return{s:503,j:{error:'Online payment onboarding is not available right now. Please contact TAQVION support.'}}}
  d.log?.('onboarding_unconfirmed',{status:r.status});return NOTYET
 }catch(e){return fail(e,d)}}
// ---------- account settings and status
export async function account(i:{userId:string;action?:string;enabled?:unknown},d:Deps):Promise<Out>{
 if(!R.uuid.test(String(i?.userId)))return BAD;
 try{
  if(i.action==='set_enabled'){if(typeof i.enabled!=='boolean')return BAD;const r=await d.rpc('sp_set_enabled',{p_user:i.userId,p_enabled:i.enabled});return{s:200,j:r}}
  if(i.action!=null&&i.action!=='get')return BAD;
  const a=await d.rpc('sp_account_for_sync',{p_user:i.userId});return{s:200,j:{connected:!!a.connected,status:a.status||'not_connected',payments_enabled:!!a.payments_enabled}}
 }catch(e){return fail(e,d)}}
export async function status(i:{userId:string},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!R.uuid.test(String(i?.userId)))return BAD;
 try{
  const a=await d.rpc('sp_account_for_sync',{p_user:i.userId});
  if(!a.connected)return{s:200,j:{connected:false,status:'not_connected'}};
  const fresh=a.last_synced_at&&Date.now()-Date.parse(a.last_synced_at)<15000;
  if(!fresh){
   const r=await d.rzp('GET','/v2/accounts/'+a.razorpay_account_id);
   if(r.status===200&&r.json?.id===a.razorpay_account_id){
    const pc=r.json.product_config||{};let rq=reqs(pc);
    if(r.json.status==='needs_clarification'||pc.activation_status==='needs_clarification'){const pr=a.product_id?await d.rzp('GET','/v2/accounts/'+a.razorpay_account_id+'/products/'+a.product_id):null;if(pr&&pr.status===200)rq=reqs(pr.json)}
    await d.rpc('sp_account_sync',{p_rzp:a.razorpay_account_id,p_status:clean(r.json.status,30)||null,p_activation:clean(pc.activation_status,30)||null,p_verification:clean(pc.active_configuration?.settlement_accounts?.[0]?.verification_status,30)||null,p_requirements:rq,p_event_ts:null});
   }else d.log?.('account_lookup_failed',{status:r.status});
   for(const trf of (a.transfers||[]).slice(0,20)){   // settlement reconciliation
    if(!R.rzpId.test(String(trf)))continue;const t=await d.rzp('GET','/v1/transfers/'+trf);
    if(t.status===200&&t.json?.id===trf)await d.rpc('sp_transfer_event',{p_trf:trf,p_source:clean(t.json.source,64),p_recipient:clean(t.json.recipient,64),p_status:clean(t.json.status,20),p_settlement:clean(t.json.settlement_status,20)||null,p_settlement_id:clean(t.json.recipient_settlement_id,64)||null,p_reversed:Number(t.json.amount_reversed)||0,p_error:safeDesc(t.json.error?.description)||null})}
  }
  const a2=await d.rpc('sp_account_for_sync',{p_user:i.userId});
  return{s:200,j:{connected:true,status:a2.status,payments_enabled:!!a2.payments_enabled,refreshed:!fresh}}
 }catch(e){return fail(e,d)}}
// ---------- order (amount comes from the ERP invoice inside the database function)
export async function order(i:{userId:string;invoiceId:string;idem?:string|null},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!R.uuid.test(String(i?.userId))||!R.uuid.test(String(i?.invoiceId)))return BAD;
 if(i.idem!=null&&(typeof i.idem!=='string'||!R.idem.test(i.idem)))return BAD;
 try{
  const t=await d.rpc('sp_prepare_order',{p_user:i.userId,p_invoice:i.invoiceId,p_idem:i.idem??null});
  const out=(oid:string)=>({s:200,j:{key_id:d.env('RAZORPAY_KEY_ID'),order_id:oid,amount:t.amount_paise,currency:'INR',invoice:t.invoice_number,transaction_id:t.tx}});
  if(t.replay){if(t.razorpay_order_id&&t.status==='created')return out(t.razorpay_order_id);if(t.status!=='created')return{s:409,j:{error:'This payment attempt is already finished. Start a new one.'}}}
  const r=await d.rzp('POST','/v1/orders',{amount:t.amount_paise,currency:'INR',receipt:String(t.tx).slice(0,40),payment_capture:true,notes:{tx:t.tx,invoice:t.invoice_number}});
  const good=r.status===200&&typeof r.json?.id==='string'&&R.rzpId.test(r.json.id)&&Number(r.json.amount)===Number(t.amount_paise)&&r.json.currency==='INR';
  if(!good){d.log?.('razorpay_order_rejected',{status:r.status});await d.rpc('sp_fail_tx',{p_tx:t.tx,p_reason:'Razorpay order creation failed'}).catch(()=>{});return{s:502,j:{error:'Payment provider unavailable. Please try again.',retryable:true}}}
  await d.rpc('sp_attach_order',{p_tx:t.tx,p_rzp:r.json.id});return out(r.json.id)
 }catch(e){return fail(e,d)}}
// ---------- capture bookkeeping and transfer to THE ORDER'S OWN seller account
async function runTransfer(d:Deps,pk:string):Promise<string>{
 const c=await d.rpc('sp_transfer_claim',{p_transfer:pk});
 if(c.state==='done')return'done';if(c.state==='busy')return'pending';if(c.state!=='go')return String(c.state);
 const ex=await d.rzp('GET','/v1/payments/'+encodeURIComponent(c.payment_id)+'/transfers');   // adopt a transfer whose reply was lost earlier
 if(ex.status===200){const m=itemsOf(ex.json).find((x:any)=>x.recipient===c.recipient&&Number(x.amount)===Number(c.amount_paise)&&x.status!=='failed'&&R.rzpId.test(String(x.id)));
  if(m){const st=m.status==='processed'?'processed':'created';await d.rpc('sp_transfer_result',{p_transfer:pk,p_trf:m.id,p_status:st,p_settlement:clean(m.settlement_status,20)||null,p_error:null});return st}}
 const r=await d.rzp('POST','/v1/payments/'+encodeURIComponent(c.payment_id)+'/transfers',{transfers:[{account:c.recipient,amount:c.amount_paise,currency:'INR',notes:{tx:c.tx,invoice:c.invoice_number},on_hold:false}]});
 if(r.status===200||r.status===201){
  const it=itemsOf(r.json)[0];
  if(it&&R.rzpId.test(String(it.id))&&it.recipient===c.recipient&&Number(it.amount)===Number(c.amount_paise)){const st=it.status==='processed'?'processed':'created';await d.rpc('sp_transfer_result',{p_transfer:pk,p_trf:it.id,p_status:st,p_settlement:clean(it.settlement_status,20)||null,p_error:null});return st}
  await d.rpc('sp_transfer_result',{p_transfer:pk,p_trf:null,p_status:'failed',p_settlement:null,p_error:'Razorpay returned an unexpected transfer'});return'failed'}
 if(r.status===0||r.status===429||r.status>=500){d.log?.('transfer_unconfirmed',{status:r.status});return'pending'}
 await d.rpc('sp_transfer_result',{p_transfer:pk,p_trf:null,p_status:'failed',p_settlement:null,p_error:safeDesc(r.json?.error?.description)||'Transfer rejected'});return'failed'}
async function settle(d:Deps,orderId:string,pay:{id:string;amount:number;method?:string}):Promise<{ok:boolean;status:string;transfer?:string}>{
 const rec=await d.rpc('sp_record_capture',{p_order:orderId,p_payment:pay.id,p_amount:pay.amount,p_method:clean(pay.method,20)||null});
 if(rec.status!=='recorded'&&rec.status!=='duplicate')return{ok:false,status:rec.status};
 const tr=rec.transfer?await runTransfer(d,rec.transfer):'none';
 return{ok:true,status:rec.status,transfer:tr}}
const PAYERR:Record<string,string>={amount_mismatch:'The paid amount does not match the invoice. Contact support.',unknown_order:'Order not found',account_mismatch:'Payment could not be allocated. Contact support.',order_already_paid:'This order was already paid. The extra payment will be refunded.'};
export async function transfer(i:{userId:string;order_id?:string;payment_id?:string;signature?:string;action?:string;transactionId?:string},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!R.uuid.test(String(i?.userId)))return BAD;
 try{
  if(i.action==='retry'){
   if(!R.uuid.test(String(i.transactionId)))return BAD;
   const tx=await d.rpc('sp_tx_for_user',{p_user:i.userId,p_tx:i.transactionId,p_order:null});if(!tx)return{s:404,j:{error:'Transaction not found'}};
   if(!tx.transfer_id||!['paid','partially_refunded'].includes(tx.status))return{s:409,j:{error:'Nothing to retry for this transaction'}};
   return{s:200,j:{transfer:await runTransfer(d,tx.transfer_id)}}}
  const bad:Out={s:400,j:{verified:false,error:'Invalid payment details'}};
  if(typeof i.order_id!=='string'||typeof i.payment_id!=='string'||typeof i.signature!=='string')return bad;
  const sig=i.signature.trim().toLowerCase();
  if(!R.rzpId.test(i.order_id)||!R.rzpId.test(i.payment_id)||!R.sig.test(sig))return bad;
  if(!safeEq(await hmacHex(d.env('RAZORPAY_KEY_SECRET'),i.order_id+'|'+i.payment_id),sig)){d.log?.('signature_mismatch',{order:i.order_id});return{s:400,j:{verified:false,error:'Payment signature is not valid'}}}
  const tx=await d.rpc('sp_tx_for_user',{p_user:i.userId,p_tx:null,p_order:i.order_id});
  if(!tx)return{s:403,j:{verified:false,error:'Order not found for this account'}};
  const p=await d.rzp('GET','/v1/payments/'+encodeURIComponent(i.payment_id));
  if(p.status===400||p.status===404)return{s:400,j:{verified:false,error:'Payment not found at Razorpay'}};
  if(p.status!==200){d.log?.('razorpay_lookup_failed',{status:p.status});return{s:202,j:{verified:false,pending:true,error:'Could not confirm with Razorpay yet'}}}
  const x=p.json||{};
  if(x.order_id!==i.order_id||Number(x.amount)!==Number(tx.amount_paise)||x.currency!=='INR')return{s:400,j:{verified:false,error:'Payment does not match the order'}};
  if(x.status==='failed')return{s:400,j:{verified:false,error:'Payment failed'}};
  if(x.status!=='captured')return{s:202,j:{verified:false,pending:true,status:clean(x.status,20)}};
  const r=await settle(d,i.order_id,{id:i.payment_id,amount:Number(x.amount),method:x.method});
  if(!r.ok)return{s:409,j:{verified:false,error:PAYERR[r.status]||'Payment could not be applied. Contact support.'}};
  return{s:200,j:{verified:true,status:r.status,transfer:r.transfer}}
 }catch(e){return fail(e,d)}}
// ---------- refunds: seller-owned, balance-checked, idempotent, transfer reversed with reverse_all
export async function refund(i:{userId:string;transactionId:string;amountPaise:unknown;reason?:string;requestId:string},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_KEY_ID','RAZORPAY_KEY_SECRET']);if(c)return c;
 if(!R.uuid.test(String(i?.userId))||!R.uuid.test(String(i?.transactionId)))return BAD;
 if(typeof i.requestId!=='string'||!R.idem.test(i.requestId))return{s:400,j:{error:'Invalid refund request'}};
 const amt=i.amountPaise;if(typeof amt!=='number'||!Number.isInteger(amt)||amt<100||amt>1e11)return{s:400,j:{error:'Invalid refund amount (minimum Rs 1.00)'}};
 const reason=clean(i.reason,200)||'Refund to customer';const rid=i.requestId;
 try{
  const b=await d.rpc('sp_refund_begin',{p_user:i.userId,p_tx:i.transactionId,p_amount:amt,p_request:rid,p_reason:reason});
  if(b.state==='not_refundable')return{s:409,j:{error:'This payment cannot be refunded'}};
  if(b.state==='invalid_amount')return{s:400,j:{error:'Invalid refund amount (at most '+Number(b.left)+' paise can still be refunded)'}};
  if(b.state==='existing'){
   if(b.refund_status==='pending'||b.refund_status==='processed')return{s:200,j:{refund_id:b.razorpay_refund_id,status:b.refund_status,replay:true,request_id:rid}};
   if(b.refund_status==='failed')return{s:409,j:{error:'This refund request already failed. Start a new refund.'}}}
  const r=await d.rzp('POST','/v1/payments/'+encodeURIComponent(b.payment_id)+'/refund',{amount:amt,reverse_all:b.reverse?true:false,notes:{request_id:rid,reason}},{'X-Refund-Idempotency':'tqs-'+rid});
  if(r.status===200&&typeof r.json?.id==='string'&&R.rzpId.test(r.json.id)&&r.json.status!=='failed'){
   const st=r.json.status==='processed'?'processed':'pending';
   const f=await d.rpc('sp_refund_finish',{p_request:rid,p_refund:r.json.id,p_status:st});
   if(b.reverse){const tl=await d.rzp('GET','/v1/payments/'+encodeURIComponent(b.payment_id)+'/transfers');if(tl.status===200)for(const t of itemsOf(tl.json))if(R.rzpId.test(String(t.id)))await d.rpc('sp_transfer_event',{p_trf:t.id,p_source:clean(t.source,64),p_recipient:clean(t.recipient,64),p_status:clean(t.status,20),p_settlement:clean(t.settlement_status,20)||null,p_settlement_id:clean(t.recipient_settlement_id,64)||null,p_reversed:Number(t.amount_reversed)||0,p_error:null}).catch(()=>{})}
   return{s:200,j:{refund_id:r.json.id,status:st,result:f.status,request_id:rid}}}
  if(r.status===0||r.status===429||r.status>=500){d.log?.('refund_unconfirmed',{status:r.status});return{s:202,j:{status:'unknown',retryable:true,request_id:rid,error:'Razorpay did not confirm the refund. Retry the same request; it cannot cause a double refund.'}}}
  await d.rpc('sp_refund_abort',{p_request:rid,p_reason:'Razorpay rejected ('+r.status+')'});
  return{s:502,j:{error:b.reverse?'Razorpay could not reverse the amount from the seller account (funds may already have been settled). The refund was not processed.':'Razorpay rejected the refund',code:clean(r.json?.error?.code,40)||undefined}}
 }catch(e){return fail(e,d)}}
// ---------- webhook
const EVENTS=['payment.captured','order.paid','payment.failed','transfer.processed','transfer.failed','settlement.processed','product.route.activated','product.route.under_review','product.route.needs_clarification','account.activated','account.under_review','account.needs_clarification','account.updated','account.suspended','account.rejected','refund.created','refund.processed','refund.failed'];
const okPay=(p:any)=>!!p&&R.rzpId.test(String(p.id))&&R.rzpId.test(String(p.order_id))&&Number.isInteger(p.amount)&&p.amount>0;
export async function webhook(i:{raw:string;sig:string|null;eventId:string|null},d:Deps):Promise<Out>{
 const c=cfg(d,['RAZORPAY_SELLER_WEBHOOK_SECRET']);if(c)return c;
 if(typeof i.raw!=='string'||!i.raw.length||i.raw.length>262144)return{s:413,j:{error:'Invalid request'}};
 const sig=String(i.sig||'').trim().toLowerCase();
 if(!R.sig.test(sig)||!safeEq(await hmacHex(d.env('RAZORPAY_SELLER_WEBHOOK_SECRET'),i.raw),sig)){d.log?.('webhook_bad_signature');return{s:401,j:{error:'Invalid signature'}}}
 let ev:any;try{ev=JSON.parse(i.raw)}catch{return BAD}
 if(!ev||typeof ev.event!=='string')return BAD;
 if(!EVENTS.includes(ev.event))return{s:200,j:{status:'ignored'}};
 const eid=i.eventId&&R.evId.test(i.eventId)?i.eventId:'body-'+await sha256Hex(i.raw);
 const pl=ev.payload||{},pay=pl.payment?.entity,rf=pl.refund?.entity,tr=pl.transfer?.entity,se=pl.settlement?.entity,mp=pl.merchant_product,ac=pl.account?.entity;
 let claimed=false;
 try{
  const c2=await d.rpc('sp_claim_event',{p_id:eid,p_type:ev.event,p_payload:{event:ev.event,payment:pay?.id,order:pay?.order_id,transfer:tr?.id,refund:rf?.id,settlement:se?.id,account:mp?.entity?.merchant_id||ac?.id,amount:pay?.amount??tr?.amount??rf?.amount}});
  if(c2==='done')return{s:200,j:{status:'duplicate'}};
  if(c2==='busy')return{s:409,j:{status:'in_progress'}};
  claimed=true;let r:any={status:'ignored'};
  const invalid=async(why:string)=>{await d.rpc('sp_audit',{p_client:null,p_actor:null,p_action:'seller_webhook_invalid_payload',p_detail:{event:ev.event,event_id:eid,why}});return{status:'invalid_payload'}};
  const e=ev.event;
  if(e==='payment.captured'||e==='order.paid'){
   if(!okPay(pay)||pay.currency!=='INR')r=await invalid('payment fields');
   else if(pay.status==='captured'&&await d.rpc('sp_tx_by_order',{p_order:pay.order_id})){const s=await settle(d,pay.order_id,{id:pay.id,amount:pay.amount,method:pay.method});r={status:s.status,transfer:s.transfer}}
  }else if(e==='payment.failed'){
   if(!okPay(pay))r=await invalid('payment fields');
   else r=await d.rpc('sp_record_failure',{p_order:pay.order_id,p_payment:pay.id,p_reason:clean(pay.error_description,200)||'Payment failed'});
  }else if(e==='transfer.processed'||e==='transfer.failed'){
   if(!tr||!R.rzpId.test(String(tr.id))||!R.rzpId.test(String(tr.recipient)))r=await invalid('transfer fields');
   else r=await d.rpc('sp_transfer_event',{p_trf:tr.id,p_source:clean(tr.source,64),p_recipient:tr.recipient,p_status:e==='transfer.failed'?'failed':clean(tr.status,20)||'processed',p_settlement:clean(tr.settlement_status,20)||null,p_settlement_id:clean(tr.recipient_settlement_id,64)||null,p_reversed:Number(tr.amount_reversed)||0,p_error:safeDesc(tr.error?.description)||null});
  }else if(e==='settlement.processed'){
   if(!se||!R.rzpId.test(String(se.id)))r=await invalid('settlement fields');
   else{const tl=await d.rzp('GET','/v1/transfers?recipient_settlement_id='+encodeURIComponent(se.id));
    if(tl.status!==200){d.log?.('settlement_lookup_failed',{status:tl.status});throw new Error('settlement lookup failed')}
    let n=0;for(const t of itemsOf(tl.json).slice(0,100)){if(!R.rzpId.test(String(t.id)))continue;const x=await d.rpc('sp_transfer_event',{p_trf:t.id,p_source:clean(t.source,64),p_recipient:clean(t.recipient,64),p_status:clean(t.status,20)||'processed',p_settlement:'settled',p_settlement_id:se.id,p_reversed:Number(t.amount_reversed)||0,p_error:null});if(x.status==='applied')n++}
    r={status:'reconciled',transfers:n}}
  }else if(e.startsWith('product.route.')){
   const en=mp?.entity;if(!en||!R.rzpId.test(String(en.merchant_id)))r=await invalid('product fields');
   else r=await d.rpc('sp_account_sync',{p_rzp:en.merchant_id,p_status:null,p_activation:clean(en.activation_status,30)||e.split('.').pop(),p_verification:null,p_requirements:reqs(mp),p_event_ts:iso(ev.created_at)});
  }else if(e.startsWith('account.')){
   if(!ac||!R.rzpId.test(String(ac.id)))r=await invalid('account fields');
   else r=await d.rpc('sp_account_sync',{p_rzp:ac.id,p_status:clean(ac.status,30)||e.split('.').pop(),p_activation:null,p_verification:null,p_requirements:null,p_event_ts:iso(ev.created_at)});
  }else{
   if(!rf||!R.rzpId.test(String(rf.id))||!R.rzpId.test(String(rf.payment_id))||!Number.isInteger(rf.amount)||rf.amount<=0)r=await invalid('refund fields');
   else{const rq=R.idem.test(String(rf.notes?.request_id))?String(rf.notes.request_id):null;r=await d.rpc('sp_refund_event',{p_payment:rf.payment_id,p_refund:rf.id,p_amount:rf.amount,p_status:e==='refund.processed'?'processed':e==='refund.failed'?'failed':'pending',p_request:rq})}
  }
  await d.rpc('sp_finish_event',{p_id:eid});
  return{s:200,j:{status:'processed',result:r.status}}
 }catch(e){if(claimed)await d.rpc('sp_release_event',{p_id:eid}).catch(()=>{});return fail(e,d)}}
