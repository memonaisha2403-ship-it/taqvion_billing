-- 003: Razorpay subscription payments. Additive only: no existing table, column or row is changed or deleted.
create sequence if not exists sub_invoice_seq;
create table if not exists payment_orders(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,plan_id uuid references plans,months int not null check(months between 1 and 24),amount_paise bigint not null check(amount_paise>0),currency text not null default 'INR',razorpay_order_id text unique,status text not null default 'created' check(status in('created','paid','failed','expired')),failure_reason text,created_by uuid,created_at timestamptz default now(),paid_at timestamptz);
create table if not exists subscription_payments(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,order_id uuid references payment_orders,razorpay_payment_id text unique not null,amount_paise bigint not null,method text,status text not null default 'captured' check(status in('captured','failed','refunded','partially_refunded')),refunded_paise bigint not null default 0,invoice_no text unique,period_start date,period_end date,failure_reason text,created_at timestamptz default now());
create table if not exists payment_refunds(id uuid primary key default gen_random_uuid(),payment_id uuid not null references subscription_payments on delete cascade,razorpay_refund_id text unique not null,amount_paise bigint not null,status text not null,reason text,created_at timestamptz default now());
create table if not exists razorpay_events(event_id text primary key,type text,payload jsonb,received_at timestamptz default now(),processed_at timestamptz);
create index if not exists po_biz on payment_orders(business_id,created_at);create index if not exists sp_biz on subscription_payments(business_id,created_at);
alter table payment_orders enable row level security;alter table subscription_payments enable row level security;alter table payment_refunds enable row level security;alter table razorpay_events enable row level security;
drop policy if exists po_r on payment_orders;create policy po_r on payment_orders for select using(business_id=(select business_id from profiles where id=auth.uid()) or is_founder());
drop policy if exists sp_r on subscription_payments;create policy sp_r on subscription_payments for select using(business_id=(select business_id from profiles where id=auth.uid()) or is_founder());
drop policy if exists rf_r on payment_refunds;create policy rf_r on payment_refunds for select using(exists(select 1 from subscription_payments s where s.id=payment_id and (s.business_id=(select business_id from profiles where id=auth.uid()) or is_founder())));
drop policy if exists ev_r on razorpay_events;create policy ev_r on razorpay_events for select using(is_founder());
-- no insert/update/delete policies: only the server (service role / security definer functions below) can write payment data.

create or replace function rzp_prepare_order(p_user uuid,p_plan uuid,p_months int) returns jsonb language plpgsql security definer set search_path=public as $$
declare b uuid; bn text; st text; pl plans%rowtype; disc numeric; price numeric; amt bigint; o uuid;
begin
 if p_months is null or p_months<1 or p_months>24 then raise exception 'Invalid months'; end if;
 select p.business_id into b from profiles p where p.id=p_user and p.role='client';
 if b is null then raise exception 'No client business for this user'; end if;
 select name,status into bn,st from businesses where id=b;
 if st='deactivated' then raise exception 'Account deactivated'; end if;
 select * into pl from plans where id=p_plan and active;
 if not found then raise exception 'Plan not available'; end if;
 select discount_pct into disc from subscriptions where business_id=b;
 price:=case when p_months=12 and pl.price_year is not null then pl.price_year else pl.price_month*p_months end;
 amt:=round(price*(1-coalesce(disc,0)/100)*100)::bigint;
 if amt<=0 then raise exception 'Invalid amount'; end if;
 insert into payment_orders(business_id,plan_id,months,amount_paise,created_by) values(b,p_plan,p_months,amt,p_user) returning id into o;
 return jsonb_build_object('order_pk',o,'amount_paise',amt,'business_id',b,'business_name',bn);
end $$;
create or replace function rzp_attach_order(p_order uuid,p_rzp text) returns void language sql security definer set search_path=public as $$update payment_orders set razorpay_order_id=p_rzp where id=p_order and razorpay_order_id is null$$;
create or replace function rzp_fail_order(p_order uuid,p_reason text) returns void language sql security definer set search_path=public as $$update payment_orders set status='failed',failure_reason=left(p_reason,300) where id=p_order and status='created'$$;
create or replace function rzp_order_for_user(p_user uuid,p_rzp text) returns jsonb language sql stable security definer set search_path=public as $$select to_jsonb(o) from payment_orders o join profiles p on p.business_id=o.business_id where p.id=p_user and o.razorpay_order_id=p_rzp$$;
create or replace function rzp_is_founder(p_user uuid) returns bool language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=p_user and role='founder')$$;
create or replace function rzp_payment_info(p_payment text) returns jsonb language sql stable security definer set search_path=public as $$select jsonb_build_object('amount_paise',s.amount_paise,'refunded_paise',s.refunded_paise,'status',s.status,'pending_paise',coalesce((select sum(r.amount_paise) from payment_refunds r where r.payment_id=s.id and r.status='pending'),0),'refund_count',(select count(*) from payment_refunds r where r.payment_id=s.id)) from subscription_payments s where s.razorpay_payment_id=p_payment and s.status<>'failed'$$;

-- Idempotent: the same payment id can be applied any number of times; the subscription is extended exactly once.
create or replace function apply_payment(p_order text,p_payment text,p_amount bigint,p_method text) returns jsonb language plpgsql security definer set search_path=public as $$
declare o payment_orders%rowtype; s subscriptions%rowtype; st date; en date; inv text;
begin
 select * into o from payment_orders where razorpay_order_id=p_order for update;
 if not found then return jsonb_build_object('status','unknown_order'); end if;
 if exists(select 1 from subscription_payments where razorpay_payment_id=p_payment and status<>'failed') then return jsonb_build_object('status','duplicate'); end if;
 if p_amount<>o.amount_paise then
  insert into audit_logs(business_id,action,detail) values(o.business_id,'payment_amount_mismatch',jsonb_build_object('order',p_order,'payment',p_payment,'paid',p_amount,'expected',o.amount_paise));
  return jsonb_build_object('status','amount_mismatch'); end if;
 delete from subscription_payments where razorpay_payment_id=p_payment and status='failed';
 if o.status='paid' then
  insert into subscription_payments(business_id,order_id,razorpay_payment_id,amount_paise,method) values(o.business_id,o.id,p_payment,p_amount,p_method);
  insert into audit_logs(business_id,action,detail) values(o.business_id,'double_payment_needs_refund',jsonb_build_object('order',p_order,'payment',p_payment));
  return jsonb_build_object('status','order_already_paid'); end if;
 select * into s from subscriptions where business_id=o.business_id for update;
 st:=greatest(coalesce(s.ends_on,current_date),current_date); en:=st+o.months*30;
 if s.id is null then insert into subscriptions(business_id,plan_id,ends_on) values(o.business_id,o.plan_id,en);
 else update subscriptions set plan_id=o.plan_id,ends_on=en where id=s.id; end if;
 inv:='TQ-SUB-'||lpad(nextval('sub_invoice_seq')::text,6,'0');
 insert into subscription_payments(business_id,order_id,razorpay_payment_id,amount_paise,method,invoice_no,period_start,period_end) values(o.business_id,o.id,p_payment,p_amount,p_method,inv,st,en);
 update payment_orders set status='paid',paid_at=now(),failure_reason=null where id=o.id;
 insert into audit_logs(business_id,action,detail) values(o.business_id,'subscription_paid',jsonb_build_object('payment',p_payment,'ends_on',en,'invoice',inv));
 return jsonb_build_object('status','applied','ends_on',en,'invoice_no',inv);
end $$;
create or replace function rzp_record_failure(p_order text,p_payment text,p_amount bigint,p_reason text) returns jsonb language plpgsql security definer set search_path=public as $$
declare o payment_orders%rowtype;
begin
 select * into o from payment_orders where razorpay_order_id=p_order for update;
 if not found then return jsonb_build_object('status','unknown_order'); end if;
 if o.status='created' then update payment_orders set status='failed',failure_reason=left(p_reason,300) where id=o.id; end if;
 insert into subscription_payments(business_id,order_id,razorpay_payment_id,amount_paise,status,failure_reason) values(o.business_id,o.id,p_payment,coalesce(p_amount,o.amount_paise),'failed',left(p_reason,300)) on conflict(razorpay_payment_id) do nothing;
 return jsonb_build_object('status','recorded');
end $$;
create or replace function apply_refund(p_payment text,p_refund text,p_amount bigint,p_status text,p_reason text) returns jsonb language plpgsql security definer set search_path=public as $$
declare sp subscription_payments%rowtype; old text; tot bigint; months int; was text;
begin
 select * into sp from subscription_payments where razorpay_payment_id=p_payment and status<>'failed' for update;
 if not found then return jsonb_build_object('status','unknown_payment'); end if;
 select status into old from payment_refunds where razorpay_refund_id=p_refund;
 if old='processed' then return jsonb_build_object('status','duplicate'); end if;
 insert into payment_refunds(payment_id,razorpay_refund_id,amount_paise,status,reason) values(sp.id,p_refund,p_amount,p_status,p_reason) on conflict(razorpay_refund_id) do update set status=excluded.status;
 if p_status<>'processed' then return jsonb_build_object('status','recorded','refund_status',p_status); end if;
 was:=sp.status;
 select coalesce(sum(amount_paise),0) into tot from payment_refunds where payment_id=sp.id and status='processed';
 update subscription_payments set refunded_paise=tot,status=case when tot>=amount_paise then 'refunded' else 'partially_refunded' end where id=sp.id;
 if tot>=sp.amount_paise and was<>'refunded' then
  select o.months into months from payment_orders o where o.id=sp.order_id;
  update subscriptions set ends_on=ends_on-coalesce(months,0)*30 where business_id=sp.business_id;
 end if;
 insert into audit_logs(business_id,action,detail) values(sp.business_id,'payment_refunded',jsonb_build_object('payment',p_payment,'refund',p_refund,'amount',p_amount));
 return jsonb_build_object('status','applied','refunded_paise',tot);
end $$;
create or replace function rzp_claim_event(p_id text,p_type text,p_payload jsonb) returns text language plpgsql security definer set search_path=public as $$
declare pa timestamptz; n int;
begin
 insert into razorpay_events(event_id,type,payload) values(p_id,p_type,p_payload) on conflict do nothing; get diagnostics n=row_count;
 if n=1 then return 'new'; end if;
 select processed_at into pa from razorpay_events where event_id=p_id;
 return case when pa is null then 'retry' else 'done' end;
end $$;
create or replace function rzp_finish_event(p_id text) returns void language sql security definer set search_path=public as $$update razorpay_events set processed_at=now() where event_id=p_id$$;
create or replace function rzp_expire_orders() returns int language plpgsql security definer set search_path=public as $$
declare n int; begin update payment_orders set status='expired' where status in('created','failed') and created_at<now()-interval '24 hours'; get diagnostics n=row_count; return n; end $$;
create or replace function queue_renewal_notices() returns int language plpgsql security definer set search_path=public as $$
declare n int; begin
 insert into notifications(business_id,title,body) select s.business_id,'Subscription expiring soon','Your subscription ends on '||s.ends_on||'. Renew to avoid interruption.' from subscriptions s where s.ends_on between current_date and current_date+7 and not exists(select 1 from notifications x where x.business_id=s.business_id and x.title='Subscription expiring soon' and x.created_at::date=current_date);
 get diagnostics n=row_count;
 insert into notifications(business_id,title,body) select s.business_id,'Subscription expired','Your subscription ended on '||s.ends_on||'. Renew now to restore access.' from subscriptions s where s.ends_on<current_date and not exists(select 1 from notifications x where x.business_id=s.business_id and x.title='Subscription expired' and x.created_at::date=current_date);
 return n; end $$;
create or replace view v_subscription_status with(security_invoker=true) as select s.business_id,b.name,pl.name as plan,s.ends_on,s.ends_on-current_date as days_left,case when s.ends_on>=current_date then 'active' when current_date<=s.ends_on+b.grace_days then 'grace' else 'expired' end as state from subscriptions s join businesses b on b.id=s.business_id left join plans pl on pl.id=s.plan_id;
create or replace view v_founder_revenue with(security_invoker=true) as select date_trunc('month',created_at)::date as month,count(*) filter(where status<>'failed') as payments,sum(amount_paise) filter(where status<>'failed') as gross_paise,sum(refunded_paise) as refunded_paise,sum(amount_paise) filter(where status<>'failed')-sum(refunded_paise) as net_paise from subscription_payments group by 1;
do $$ declare f text; begin
 foreach f in array array['rzp_prepare_order(uuid,uuid,int)','rzp_attach_order(uuid,text)','rzp_fail_order(uuid,text)','rzp_order_for_user(uuid,text)','rzp_is_founder(uuid)','rzp_payment_info(text)','apply_payment(text,text,bigint,text)','rzp_record_failure(text,text,bigint,text)','apply_refund(text,text,bigint,text,text)','rzp_claim_event(text,text,jsonb)','rzp_finish_event(text)','rzp_expire_orders()','queue_renewal_notices()'] loop
  execute format('revoke all on function %s from public,anon,authenticated',f);
  if exists(select 1 from pg_roles where rolname='service_role') then execute format('grant execute on function %s to service_role',f); end if;
 end loop; end $$;
-- Optional daily jobs (enable the pg_cron extension in Supabase first):
-- select cron.schedule('tq-renewal-notices','0 3 * * *','select queue_renewal_notices()');
-- select cron.schedule('tq-expire-orders','30 3 * * *','select rzp_expire_orders()');
