-- 004: Phase 2 hardening. Safe to run on top of 003 (and to run twice). Adds columns and replaces functions; deletes no data.
alter table payment_refunds add column if not exists request_id text;
alter table payment_refunds add column if not exists requested_by uuid;
alter table payment_refunds add column if not exists failure_reason text;
alter table payment_refunds alter column razorpay_refund_id drop not null;   -- a refund is reserved before Razorpay assigns its id
create unique index if not exists payment_refunds_request_id_key on payment_refunds(request_id) where request_id is not null;
do $$ begin if not exists(select 1 from pg_constraint where conname='sp_refund_bounds') then
 alter table subscription_payments add constraint sp_refund_bounds check(refunded_paise>=0 and refunded_paise<=amount_paise) not valid; end if; end $$;

-- Order creation: same rules as 003 plus a rate limit (20 orders per business per hour).
create or replace function rzp_prepare_order(p_user uuid,p_plan uuid,p_months int) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare b uuid; bn text; st text; pl plans%rowtype; disc numeric; price numeric; amt bigint; o uuid;
begin
 if p_months is null or p_months<1 or p_months>24 then raise exception 'Invalid months'; end if;
 select p.business_id into b from profiles p where p.id=p_user and p.role='client';
 if b is null then raise exception 'No client business for this user'; end if;
 select name,status into bn,st from businesses where id=b;
 if st='deactivated' then raise exception 'Account deactivated'; end if;
 if (select count(*) from payment_orders where business_id=b and created_at>now()-interval '1 hour')>=20 then raise exception 'RATE_LIMIT'; end if;
 select * into pl from plans where id=p_plan and active;
 if not found then raise exception 'Plan not available'; end if;
 select discount_pct into disc from subscriptions where business_id=b;
 price:=case when p_months=12 and pl.price_year is not null then pl.price_year else pl.price_month*p_months end;
 amt:=round(price*(1-coalesce(disc,0)/100)*100)::bigint;
 if amt<=0 then raise exception 'Invalid amount'; end if;
 insert into payment_orders(business_id,plan_id,months,amount_paise,created_by) values(b,p_plan,p_months,amt,p_user) returning id into o;
 return jsonb_build_object('order_pk',o,'amount_paise',amt,'business_id',b,'business_name',bn);
end $$;

-- Pending and reserved refunds both count against the refundable balance.
create or replace function rzp_payment_info(p_payment text) returns jsonb language sql stable security definer set search_path=public,pg_temp as $$select jsonb_build_object('amount_paise',s.amount_paise,'refunded_paise',s.refunded_paise,'status',s.status,'pending_paise',coalesce((select sum(r.amount_paise) from payment_refunds r where r.payment_id=s.id and r.status in('pending','requested')),0),'refund_count',(select count(*) from payment_refunds r where r.payment_id=s.id)) from subscription_payments s where s.razorpay_payment_id=p_payment and s.status<>'failed'$$;

create or replace function rzp_audit(p_user uuid,p_action text,p_detail jsonb) returns void language sql security definer set search_path=public,pg_temp as $$insert into audit_logs(actor,action,detail) values(p_user,left(p_action,60),p_detail)$$;

-- Webhook events: a claimed-but-unfinished event is "busy" for 30 seconds (concurrent delivery), then retryable.
create or replace function rzp_claim_event(p_id text,p_type text,p_payload jsonb) returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare n int; pa timestamptz; ra timestamptz; k text:=left(p_id,120);
begin
 insert into razorpay_events(event_id,type,payload) values(k,left(p_type,60),p_payload) on conflict do nothing; get diagnostics n=row_count;
 if n=1 then return 'new'; end if;
 select processed_at,received_at into pa,ra from razorpay_events where event_id=k for update;
 if pa is not null then return 'done'; end if;
 if ra>now()-interval '30 seconds' then return 'busy'; end if;
 update razorpay_events set received_at=now() where event_id=k; return 'retry';
end $$;
create or replace function rzp_release_event(p_id text) returns void language sql security definer set search_path=public,pg_temp as $$update razorpay_events set received_at=now()-interval '1 hour' where event_id=left(p_id,120) and processed_at is null$$;

-- Refunds: 6th argument links a Razorpay refund to the Founder request that created it. Replaces the 5-argument version from 003.
drop function if exists apply_refund(text,text,bigint,text,text);
create or replace function apply_refund(p_payment text,p_refund text,p_amount bigint,p_status text,p_reason text,p_request text default null) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare sp subscription_payments%rowtype; rr payment_refunds%rowtype; tot bigint; months int; was text; hit bool:=false;
begin
 if p_status not in('pending','processed','failed') then return jsonb_build_object('status','invalid_status'); end if;
 select * into sp from subscription_payments where razorpay_payment_id=p_payment and status<>'failed' for update;
 if not found then return jsonb_build_object('status','unknown_payment'); end if;
 select * into rr from payment_refunds where razorpay_refund_id=p_refund for update; hit:=found;
 if not hit and p_request is not null then select * into rr from payment_refunds where request_id=p_request and payment_id=sp.id and razorpay_refund_id is null for update; hit:=found; end if;
 if hit then
  if rr.payment_id<>sp.id then return jsonb_build_object('status','mismatch'); end if;
  if rr.status='processed' then return jsonb_build_object('status','duplicate'); end if;
  if rr.status='failed' and p_status<>'processed' then return jsonb_build_object('status','duplicate'); end if;
  update payment_refunds set razorpay_refund_id=p_refund,status=p_status,amount_paise=p_amount where id=rr.id;
 else
  insert into payment_refunds(payment_id,razorpay_refund_id,amount_paise,status,reason,request_id) values(sp.id,p_refund,p_amount,p_status,left(p_reason,200),p_request);
 end if;
 if p_status<>'processed' then return jsonb_build_object('status','recorded','refund_status',p_status); end if;
 was:=sp.status;
 select coalesce(sum(amount_paise),0) into tot from payment_refunds where payment_id=sp.id and status='processed';
 update subscription_payments set refunded_paise=least(tot,amount_paise),status=case when tot>=amount_paise then 'refunded' else 'partially_refunded' end where id=sp.id;
 if tot>=sp.amount_paise and was<>'refunded' then
  select o.months into months from payment_orders o where o.id=sp.order_id;
  update subscriptions set ends_on=ends_on-coalesce(months,0)*30 where business_id=sp.business_id;
 end if;
 insert into audit_logs(business_id,action,detail) values(sp.business_id,'payment_refunded',jsonb_build_object('payment',p_payment,'refund',p_refund,'amount',p_amount));
 return jsonb_build_object('status','applied','refunded_paise',least(tot,sp.amount_paise));
end $$;

-- Safe refund retries: reserve first (atomic, one row per request id), then call Razorpay, then finish.
create or replace function rzp_refund_begin(p_user uuid,p_payment text,p_amount bigint,p_request text,p_reason text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare sp subscription_payments%rowtype; ex payment_refunds%rowtype; pend bigint; lft bigint;
begin
 if not exists(select 1 from profiles where id=p_user and role='founder') then raise exception 'Forbidden'; end if;
 if p_request is null or p_request !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'Invalid request id'; end if;
 select * into sp from subscription_payments where razorpay_payment_id=p_payment and status<>'failed' for update;   -- any state, so a finished request can still be replayed
 if not found then return jsonb_build_object('state','no_payment'); end if;
 select * into ex from payment_refunds where request_id=p_request for update;
 if found then
  if ex.payment_id<>sp.id or ex.amount_paise<>p_amount then raise exception 'Invalid request id'; end if;
  return jsonb_build_object('state','existing','refund_status',ex.status,'razorpay_refund_id',ex.razorpay_refund_id);
 end if;
 select coalesce(sum(amount_paise),0) into pend from payment_refunds where payment_id=sp.id and status in('pending','requested');
 lft:=sp.amount_paise-sp.refunded_paise-pend;
 if p_amount is null or p_amount<=0 or p_amount>lft then return jsonb_build_object('state','invalid_amount','left',lft); end if;
 insert into payment_refunds(payment_id,amount_paise,status,reason,request_id,requested_by) values(sp.id,p_amount,'requested',left(p_reason,200),p_request,p_user);
 insert into audit_logs(actor,business_id,action,detail) values(p_user,sp.business_id,'refund_requested',jsonb_build_object('payment',p_payment,'amount',p_amount,'request',p_request));
 return jsonb_build_object('state','reserved');
end $$;
create or replace function rzp_refund_finish(p_request text,p_refund text,p_status text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare pidx uuid; pid text; r payment_refunds%rowtype; o payment_refunds%rowtype;
begin
 select payment_id into pidx from payment_refunds where request_id=p_request;
 if pidx is null then return jsonb_build_object('status','unknown_request'); end if;
 select razorpay_payment_id into pid from subscription_payments where id=pidx for update;   -- same lock order as begin/apply_refund
 select * into r from payment_refunds where request_id=p_request for update;
 select * into o from payment_refunds where razorpay_refund_id=p_refund and id<>r.id for update;
 if found then   -- the webhook already recorded this refund: merge into that row
  delete from payment_refunds where id=r.id;
  update payment_refunds set request_id=p_request,requested_by=r.requested_by where id=o.id;
  if p_status='processed' then return apply_refund(pid,p_refund,o.amount_paise,'processed',o.reason,p_request); end if;
  return jsonb_build_object('status','merged','refund_status',o.status);
 end if;
 update payment_refunds set razorpay_refund_id=p_refund,status='pending' where id=r.id and status='requested';
 if p_status='processed' then return apply_refund(pid,p_refund,r.amount_paise,'processed',r.reason,p_request); end if;
 return jsonb_build_object('status','recorded','refund_status','pending');
end $$;
create or replace function rzp_refund_abort(p_request text,p_reason text) returns void language sql security definer set search_path=public,pg_temp as $$update payment_refunds set status='failed',failure_reason=left(p_reason,200) where request_id=p_request and status='requested'$$;

do $$ declare f text; begin
 foreach f in array array['rzp_prepare_order(uuid,uuid,int)','rzp_payment_info(text)','rzp_audit(uuid,text,jsonb)','rzp_claim_event(text,text,jsonb)','rzp_release_event(text)','apply_refund(text,text,bigint,text,text,text)','rzp_refund_begin(uuid,text,bigint,text,text)','rzp_refund_finish(text,text,text)','rzp_refund_abort(text,text)'] loop
  execute format('revoke all on function %s from public,anon,authenticated',f);
  if exists(select 1 from pg_roles where rolname='service_role') then execute format('grant execute on function %s to service_role',f); end if;
 end loop; end $$;
