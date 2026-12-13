-- 005: Seller payments with Razorpay Route linked accounts. ADDITIVE ONLY: creates new tables, views and functions.
-- Nothing existing is altered or deleted. Tenant key: client_id references businesses(id), as in every other table.
-- Never run against production without a backup and explicit approval. Rollback: migrations/rollback/005_seller_route_rollback.sql
create table if not exists seller_payment_accounts(
 id uuid primary key default gen_random_uuid(),
 client_id uuid not null unique references businesses(id) on delete cascade,
 razorpay_account_id text unique,
 status text not null default 'not_connected' check(status in('not_connected','created','under_review','needs_clarification','activated','suspended','rejected')),
 product_id text, activation_status text, settlement_verification text,
 requirements jsonb not null default '[]'::jsonb,
 legal_business_name text, business_type text, contact_email text,
 settlement_method text check(settlement_method in('bank_account','upi')), settlement_hint text, settlement_ifsc text,   -- masked hint only (last 4 or masked VPA); full details are never stored
 payments_enabled boolean not null default false,
 last_event_at timestamptz, last_synced_at timestamptz, connected_at timestamptz, activated_at timestamptz,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table if not exists seller_payment_onboarding(
 id uuid primary key default gen_random_uuid(),
 client_id uuid not null references businesses(id) on delete cascade,
 account_id uuid not null references seller_payment_accounts(id) on delete cascade,
 attempt_no int not null default 1,
 idempotency_key uuid not null unique,
 status text not null default 'submitted' check(status in('submitted','completed','failed')),
 summary jsonb not null default '{}'::jsonb,           -- non-sensitive summary only (business type, method). Never PAN or bank numbers.
 error_code text, error_message text,
 created_at timestamptz not null default now(), completed_at timestamptz);
create unique index if not exists spo_one_open on seller_payment_onboarding(account_id) where status='submitted';
create table if not exists seller_payment_transactions(
 id uuid primary key default gen_random_uuid(),
 client_id uuid not null references businesses(id) on delete cascade,
 account_id uuid not null references seller_payment_accounts(id),
 invoice_id uuid not null references invoices(id),
 invoice_number text,
 amount_paise bigint not null check(amount_paise>=100),
 currency text not null default 'INR' check(currency='INR'),
 razorpay_order_id text unique, razorpay_payment_id text unique, idem_key text,
 status text not null default 'created' check(status in('created','paid','failed','expired','partially_refunded','refunded')),
 failure_reason text, method text,
 refunded_paise bigint not null default 0,
 erp_payment_id uuid, created_by uuid,
 created_at timestamptz not null default now(), paid_at timestamptz, updated_at timestamptz not null default now(),
 constraint spt_refund_bound check(refunded_paise>=0 and refunded_paise<=amount_paise),
 unique(client_id,idem_key));
create unique index if not exists spt_one_open_per_invoice on seller_payment_transactions(invoice_id) where status='created';
create index if not exists spt_client on seller_payment_transactions(client_id,created_at desc);
create table if not exists seller_payment_transfers(
 id uuid primary key default gen_random_uuid(),
 client_id uuid not null references businesses(id) on delete cascade,
 transaction_id uuid not null unique references seller_payment_transactions(id) on delete cascade,
 account_id uuid not null references seller_payment_accounts(id),
 recipient_account_id text not null,
 razorpay_transfer_id text unique,
 request_key text not null unique,
 amount_paise bigint not null check(amount_paise>=100),
 amount_reversed_paise bigint not null default 0,
 status text not null default 'requested' check(status in('requested','created','processed','failed')),
 settlement_status text, recipient_settlement_id text,
 failure_description text,
 attempts int not null default 0, last_attempt_at timestamptz,
 created_at timestamptz not null default now(), processed_at timestamptz, settled_at timestamptz,
 constraint spf_reversal_bound check(amount_reversed_paise>=0 and amount_reversed_paise<=amount_paise));
create index if not exists spf_client on seller_payment_transfers(client_id,created_at desc);
create table if not exists seller_payment_refunds(
 id uuid primary key default gen_random_uuid(),
 client_id uuid not null references businesses(id) on delete cascade,
 transaction_id uuid not null references seller_payment_transactions(id) on delete cascade,
 request_id text not null unique,
 razorpay_refund_id text unique,
 amount_paise bigint not null check(amount_paise>0),
 status text not null default 'requested' check(status in('requested','pending','processed','failed')),
 reverse_transfer boolean not null default true,
 reason text, failure_reason text, requested_by uuid,
 created_at timestamptz not null default now());
create table if not exists seller_payment_webhook_events(
 event_id text primary key, type text, payload jsonb,
 received_at timestamptz not null default now(), processed_at timestamptz);
create table if not exists seller_payment_audit_logs(
 id uuid primary key default gen_random_uuid(),
 client_id uuid, actor uuid, action text not null, detail jsonb,
 created_at timestamptz not null default now());
create index if not exists spal_client on seller_payment_audit_logs(client_id,created_at desc);

-- Row Level Security: a client reads only its own rows; nobody can write from the browser. Founder never reads these tables directly.
do $$ declare t text; begin
 foreach t in array array['seller_payment_accounts','seller_payment_onboarding','seller_payment_transactions','seller_payment_transfers','seller_payment_refunds','seller_payment_audit_logs'] loop
  execute format('alter table %I enable row level security',t);
  execute format('drop policy if exists own_read on %I',t);
  execute format('create policy own_read on %I for select using(client_id=(select business_id from profiles where id=auth.uid()))',t);
 end loop; end $$;
alter table seller_payment_webhook_events enable row level security;   -- no policy: invisible to browsers

-- Founder monitoring: connection and onboarding status only. No bank, PAN, email, amounts or Razorpay ids.
create or replace view v_seller_payments_founder as
select b.id as client_id,b.name as client_name,coalesce(a.status,'not_connected') as status,coalesce(a.payments_enabled,false) as payments_enabled,
 a.connected_at,a.activated_at,a.last_synced_at,
 (select count(*) from seller_payment_transactions t where t.client_id=b.id and t.status in('paid','partially_refunded','refunded')) as paid_transactions,
 (select count(*) from seller_payment_transfers f where f.client_id=b.id and f.status='failed') as failed_transfers,
 (select count(*) from seller_payment_transfers f where f.client_id=b.id and f.status in('requested','created')) as pending_transfers
from businesses b left join seller_payment_accounts a on a.client_id=b.id where is_founder();
revoke all on v_seller_payments_founder from public,anon; grant select on v_seller_payments_founder to authenticated;

-- ===== server-side functions (callable only by the server role; browsers cannot call any of them)
create or replace function sp_audit(p_client uuid,p_actor uuid,p_action text,p_detail jsonb) returns void language sql security definer set search_path=public,pg_temp as $$insert into seller_payment_audit_logs(client_id,actor,action,detail) values(p_client,p_actor,left(p_action,60),p_detail)$$;
create or replace function sp_client_any(p_user uuid) returns uuid language plpgsql stable security definer set search_path=public,pg_temp as $$
declare b uuid; begin select business_id into b from profiles where id=p_user and role='client'; if b is null then raise exception 'No client business'; end if; return b; end $$;
create or replace function sp_client_of(p_user uuid) returns uuid language plpgsql stable security definer set search_path=public,pg_temp as $$
declare b uuid; st text; ends date; grace int;
begin b:=sp_client_any(p_user);
 select bu.status,s.ends_on,bu.grace_days into st,ends,grace from businesses bu left join subscriptions s on s.business_id=bu.id where bu.id=b;
 if st<>'active' or ends is null or current_date>ends+grace then raise exception 'Account inactive'; end if; return b; end $$;

create or replace function sp_onboarding_start(p_user uuid,p_idem uuid,p_summary jsonb) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_of(p_user); a seller_payment_accounts%rowtype; ob seller_payment_onboarding%rowtype;
begin
 select * into a from seller_payment_accounts where client_id=c for update;
 if not found then insert into seller_payment_accounts(client_id) values(c) returning * into a; end if;
 if a.razorpay_account_id is not null then raise exception 'ALREADY_CONNECTED'; end if;
 select * into ob from seller_payment_onboarding where account_id=a.id and status='submitted' and created_at>now()-interval '24 hours' order by created_at desc limit 1;
 if found then return jsonb_build_object('attempt',ob.id,'idem',ob.idempotency_key,'reference_id',a.id,'resumed',true); end if;
 update seller_payment_onboarding set status='failed',error_code='STALE',completed_at=now() where account_id=a.id and status='submitted';
 if (select count(*) from seller_payment_onboarding where client_id=c and created_at>now()-interval '1 hour')>=5 then raise exception 'RATE_LIMIT'; end if;
 insert into seller_payment_onboarding(client_id,account_id,attempt_no,idempotency_key,summary) values(c,a.id,(select count(*)+1 from seller_payment_onboarding where account_id=a.id),p_idem,coalesce(p_summary,'{}')) returning * into ob;
 perform sp_audit(c,p_user,'onboarding_started',jsonb_build_object('attempt',ob.id));
 return jsonb_build_object('attempt',ob.id,'idem',ob.idempotency_key,'reference_id',a.id,'resumed',false);
end $$;
create or replace function sp_onboarding_finish(p_attempt uuid,p_rzp text,p_status text,p_product text,p_activation text,p_verification text,p_method text,p_hint text,p_ifsc text,p_name text,p_btype text,p_email text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare ob seller_payment_onboarding%rowtype; a seller_payment_accounts%rowtype; ns text;
begin
 select * into ob from seller_payment_onboarding where id=p_attempt for update;
 if not found then return jsonb_build_object('status','unknown_attempt'); end if;
 select * into a from seller_payment_accounts where id=ob.account_id for update;
 if a.razorpay_account_id is not null and a.razorpay_account_id<>p_rzp then raise exception 'ALREADY_CONNECTED'; end if;
 ns:=case when p_status in('created','under_review','needs_clarification','activated','suspended','rejected') then p_status else 'created' end;
 update seller_payment_accounts set razorpay_account_id=p_rzp,status=ns,product_id=p_product,activation_status=p_activation,settlement_verification=p_verification,settlement_method=p_method,settlement_hint=left(p_hint,40),settlement_ifsc=left(p_ifsc,11),legal_business_name=left(p_name,200),business_type=p_btype,contact_email=left(p_email,200),connected_at=coalesce(connected_at,now()),activated_at=case when ns='activated' then coalesce(activated_at,now()) else activated_at end,last_synced_at=now(),updated_at=now() where id=a.id;
 update seller_payment_onboarding set status='completed',completed_at=now() where id=ob.id;
 perform sp_audit(a.client_id,null,'onboarding_completed',jsonb_build_object('status',ns));
 return jsonb_build_object('status','applied','account_status',ns);
end $$;
create or replace function sp_onboarding_fail(p_attempt uuid,p_code text,p_message text) returns void language sql security definer set search_path=public,pg_temp as $$
update seller_payment_onboarding set status='failed',error_code=left(p_code,60),error_message=left(p_message,200),completed_at=now() where id=p_attempt and status='submitted'$$;
create or replace function sp_account_for_sync(p_user uuid) returns jsonb language plpgsql stable security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_any(p_user); a seller_payment_accounts%rowtype;
begin select * into a from seller_payment_accounts where client_id=c; if not found then return jsonb_build_object('connected',false); end if;
 return jsonb_build_object('connected',a.razorpay_account_id is not null,'account_pk',a.id,'razorpay_account_id',a.razorpay_account_id,'product_id',a.product_id,'status',a.status,'last_synced_at',a.last_synced_at,'payments_enabled',a.payments_enabled,
  'transfers',coalesce((select jsonb_agg(f.razorpay_transfer_id) from (select razorpay_transfer_id from seller_payment_transfers where client_id=c and razorpay_transfer_id is not null and (status in('created','processed') and coalesce(settlement_status,'pending')<>'settled') order by created_at desc limit 20) f),'[]'::jsonb));
end $$;
create or replace function sp_account_sync(p_rzp text,p_status text,p_activation text,p_verification text,p_requirements jsonb,p_event_ts timestamptz) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare a seller_payment_accounts%rowtype; ns text; ts timestamptz:=coalesce(p_event_ts,now());
begin
 select * into a from seller_payment_accounts where razorpay_account_id=p_rzp for update;
 if not found then return jsonb_build_object('status','unknown_account'); end if;
 if p_event_ts is not null and a.last_event_at is not null and p_event_ts<a.last_event_at then return jsonb_build_object('status','ignored_old'); end if;
 ns:=coalesce(nullif(p_status,''),case p_activation when 'activated' then 'activated' when 'under_review' then 'under_review' when 'needs_clarification' then 'needs_clarification' else a.status end);
 if ns not in('created','under_review','needs_clarification','activated','suspended','rejected') then ns:=a.status; end if;
 update seller_payment_accounts set status=ns,activation_status=coalesce(p_activation,activation_status),settlement_verification=coalesce(p_verification,settlement_verification),requirements=coalesce(p_requirements,requirements),
  payments_enabled=case when ns='activated' then payments_enabled else false end,
  activated_at=case when ns='activated' and a.status<>'activated' then now() else activated_at end,last_event_at=ts,last_synced_at=now(),updated_at=now() where id=a.id;
 if ns<>a.status then perform sp_audit(a.client_id,null,'account_status_changed',jsonb_build_object('from',a.status,'to',ns)); end if;
 return jsonb_build_object('status','applied','account_status',ns);
end $$;
create or replace function sp_set_enabled(p_user uuid,p_enabled boolean) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_of(p_user); a seller_payment_accounts%rowtype;
begin select * into a from seller_payment_accounts where client_id=c for update;
 if not found or a.razorpay_account_id is null then raise exception 'NOT_CONNECTED'; end if;
 if p_enabled and a.status<>'activated' then raise exception 'ACCOUNT_NOT_ACTIVE'; end if;
 update seller_payment_accounts set payments_enabled=p_enabled,updated_at=now() where id=a.id;
 perform sp_audit(c,p_user,case when p_enabled then 'payments_enabled' else 'payments_disabled' end,'{}'::jsonb);
 return jsonb_build_object('payments_enabled',p_enabled);
end $$;

-- Orders: the amount is read from the ERP invoice here, never from the browser.
create or replace function sp_prepare_order(p_user uuid,p_invoice uuid,p_idem text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_of(p_user); a seller_payment_accounts%rowtype; inv invoices%rowtype; t seller_payment_transactions%rowtype; bal numeric; amt bigint;
begin
 select * into a from seller_payment_accounts where client_id=c;
 if not found or a.razorpay_account_id is null then raise exception 'NOT_CONNECTED'; end if;
 if a.status<>'activated' then raise exception 'ACCOUNT_NOT_ACTIVE'; end if;
 if not a.payments_enabled then raise exception 'PAYMENTS_DISABLED'; end if;
 if p_idem is not null then
  select * into t from seller_payment_transactions where client_id=c and idem_key=p_idem;
  if found then return jsonb_build_object('tx',t.id,'amount_paise',t.amount_paise,'invoice_number',t.invoice_number,'razorpay_order_id',t.razorpay_order_id,'status',t.status,'replay',true); end if;
 end if;
 select * into inv from invoices where id=p_invoice and business_id=c;
 if not found then raise exception 'INVOICE_NOT_FOUND'; end if;
 if inv.doc_type<>'sale' then raise exception 'INVOICE_NOT_PAYABLE'; end if;
 bal:=inv.total-inv.paid_amount; if bal<=0 then raise exception 'INVOICE_NOT_PAYABLE'; end if;
 amt:=round(bal*100)::bigint; if amt<100 then raise exception 'AMOUNT_TOO_SMALL'; end if;
 update seller_payment_transactions set status='expired',updated_at=now() where invoice_id=inv.id and status='created' and created_at<now()-interval '30 minutes';
 select * into t from seller_payment_transactions where invoice_id=inv.id and status='created' for update;   -- a customer who closed the payment window can reopen the SAME order if nothing changed
 if found then
  if t.amount_paise=amt and t.razorpay_order_id is not null then return jsonb_build_object('tx',t.id,'amount_paise',t.amount_paise,'invoice_number',t.invoice_number,'razorpay_order_id',t.razorpay_order_id,'status',t.status,'replay',true); end if;
  update seller_payment_transactions set status='expired',updated_at=now() where id=t.id;
 end if;
 if (select count(*) from seller_payment_transactions where client_id=c and created_at>now()-interval '1 hour')>=30 then raise exception 'RATE_LIMIT'; end if;
 begin
  insert into seller_payment_transactions(client_id,account_id,invoice_id,invoice_number,amount_paise,idem_key,created_by) values(c,a.id,inv.id,inv.number,amt,p_idem,p_user) returning * into t;
 exception when unique_violation then raise exception 'OPEN_ORDER_EXISTS'; end;
 return jsonb_build_object('tx',t.id,'amount_paise',amt,'invoice_number',inv.number,'razorpay_order_id',null,'status','created','replay',false);
end $$;
create or replace function sp_attach_order(p_tx uuid,p_rzp text) returns void language sql security definer set search_path=public,pg_temp as $$update seller_payment_transactions set razorpay_order_id=p_rzp,updated_at=now() where id=p_tx and razorpay_order_id is null$$;
create or replace function sp_fail_tx(p_tx uuid,p_reason text) returns void language sql security definer set search_path=public,pg_temp as $$update seller_payment_transactions set status='failed',failure_reason=left(p_reason,200),updated_at=now() where id=p_tx and status='created'$$;
create or replace function sp_tx_for_user(p_user uuid,p_tx uuid,p_order text) returns jsonb language plpgsql stable security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_any(p_user); r jsonb;
begin select to_jsonb(t)||jsonb_build_object('recipient',a.razorpay_account_id,'transfer_id',f.id,'transfer_status',f.status) into r from seller_payment_transactions t join seller_payment_accounts a on a.id=t.account_id left join seller_payment_transfers f on f.transaction_id=t.id
  where t.client_id=c and ((p_tx is not null and t.id=p_tx) or (p_order is not null and t.razorpay_order_id=p_order)); return r; end $$;
create or replace function sp_tx_by_order(p_order text) returns jsonb language sql stable security definer set search_path=public,pg_temp as $$select to_jsonb(t)||jsonb_build_object('recipient',a.razorpay_account_id,'transfer_id',f.id,'transfer_status',f.status) from seller_payment_transactions t join seller_payment_accounts a on a.id=t.account_id left join seller_payment_transfers f on f.transaction_id=t.id where t.razorpay_order_id=p_order$$;

-- A captured payment is recorded once: ERP payment row (existing billing trigger updates the invoice) plus a transfer request to THIS seller only.
create or replace function sp_record_capture(p_order text,p_payment text,p_amount bigint,p_method text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare t seller_payment_transactions%rowtype; a seller_payment_accounts%rowtype; erp uuid; tr uuid;
begin
 select * into t from seller_payment_transactions where razorpay_order_id=p_order for update;
 if not found then return jsonb_build_object('status','unknown_order'); end if;
 if t.razorpay_payment_id=p_payment then return jsonb_build_object('status','duplicate','transfer',(select id from seller_payment_transfers where transaction_id=t.id)); end if;
 if p_amount<>t.amount_paise then
  perform sp_audit(t.client_id,null,'seller_amount_mismatch',jsonb_build_object('order',p_order,'payment',p_payment,'paid',p_amount,'expected',t.amount_paise));
  return jsonb_build_object('status','amount_mismatch'); end if;
 if t.status in('paid','partially_refunded','refunded') then
  perform sp_audit(t.client_id,null,'seller_double_payment_needs_refund',jsonb_build_object('order',p_order,'payment',p_payment));
  return jsonb_build_object('status','order_already_paid'); end if;
 select * into a from seller_payment_accounts where id=t.account_id;
 if a.client_id<>t.client_id or a.razorpay_account_id is null then
  perform sp_audit(t.client_id,null,'seller_account_mismatch',jsonb_build_object('order',p_order));
  return jsonb_build_object('status','account_mismatch'); end if;
 insert into payments(business_id,invoice_id,amount,method,note) values(t.client_id,t.invoice_id,round(t.amount_paise/100.0,2),'razorpay','Razorpay '||p_payment) returning id into erp;
 update seller_payment_transactions set status='paid',razorpay_payment_id=p_payment,method=left(p_method,20),paid_at=now(),erp_payment_id=erp,failure_reason=null,updated_at=now() where id=t.id;
 insert into seller_payment_transfers(client_id,transaction_id,account_id,recipient_account_id,amount_paise,request_key) values(t.client_id,t.id,a.id,a.razorpay_account_id,t.amount_paise,'tq-trf-'||t.id) returning id into tr;
 perform sp_audit(t.client_id,null,'seller_payment_recorded',jsonb_build_object('tx',t.id,'payment',p_payment));
 return jsonb_build_object('status','recorded','transfer',tr);
end $$;
create or replace function sp_record_failure(p_order text,p_payment text,p_reason text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare t seller_payment_transactions%rowtype; begin select * into t from seller_payment_transactions where razorpay_order_id=p_order for update;
 if not found then return jsonb_build_object('status','unknown_order'); end if;
 if t.status='created' then update seller_payment_transactions set status='failed',failure_reason=left(p_reason,200),updated_at=now() where id=t.id; end if;
 return jsonb_build_object('status','recorded'); end $$;

create or replace function sp_transfer_claim(p_transfer uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare f seller_payment_transfers%rowtype; t seller_payment_transactions%rowtype; a seller_payment_accounts%rowtype;
begin
 select * into f from seller_payment_transfers where id=p_transfer for update;
 if not found then return jsonb_build_object('state','unknown'); end if;
 if f.razorpay_transfer_id is not null and f.status in('created','processed') then return jsonb_build_object('state','done'); end if;
 if f.attempts>=8 then return jsonb_build_object('state','exhausted'); end if;
 if f.attempts>0 and f.last_attempt_at>now()-interval '15 seconds' and f.status='requested' then return jsonb_build_object('state','busy'); end if;
 select * into t from seller_payment_transactions where id=f.transaction_id;
 select * into a from seller_payment_accounts where id=f.account_id;
 if a.client_id<>f.client_id or a.razorpay_account_id is distinct from f.recipient_account_id or t.client_id<>f.client_id then
  perform sp_audit(f.client_id,null,'seller_transfer_blocked_recipient_changed',jsonb_build_object('transfer',f.id)); return jsonb_build_object('state','blocked'); end if;
 update seller_payment_transfers set attempts=attempts+1,last_attempt_at=now(),status='requested' where id=f.id;
 return jsonb_build_object('state','go','recipient',f.recipient_account_id,'amount_paise',f.amount_paise,'payment_id',t.razorpay_payment_id,'tx',t.id,'invoice_number',t.invoice_number);
end $$;
create or replace function sp_transfer_result(p_transfer uuid,p_trf text,p_status text,p_settlement text,p_error text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare f seller_payment_transfers%rowtype;
begin select * into f from seller_payment_transfers where id=p_transfer for update; if not found then return jsonb_build_object('status','unknown'); end if;
 if f.status='processed' and p_status<>'processed' then return jsonb_build_object('status','kept'); end if;
 update seller_payment_transfers set razorpay_transfer_id=coalesce(p_trf,razorpay_transfer_id),status=case when p_status in('created','processed','failed') then p_status else status end,settlement_status=coalesce(p_settlement,settlement_status),
  failure_description=case when p_status='failed' then left(p_error,200) else failure_description end,processed_at=case when p_status='processed' then coalesce(processed_at,now()) else processed_at end where id=f.id;
 return jsonb_build_object('status','applied'); end $$;
create or replace function sp_transfer_event(p_trf text,p_source text,p_recipient text,p_status text,p_settlement text,p_settlement_id text,p_reversed bigint,p_error text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare f seller_payment_transfers%rowtype; ns text;
begin
 select * into f from seller_payment_transfers where razorpay_transfer_id=p_trf for update;
 if not found then
  select f2.* into f from seller_payment_transfers f2 join seller_payment_transactions t2 on t2.id=f2.transaction_id where t2.razorpay_payment_id=p_source and f2.razorpay_transfer_id is null for update of f2;
  if not found then return jsonb_build_object('status','unknown_transfer'); end if;
 end if;
 if f.recipient_account_id<>p_recipient then
  perform sp_audit(f.client_id,null,'seller_transfer_recipient_mismatch',jsonb_build_object('transfer',f.id,'got',p_recipient)); return jsonb_build_object('status','recipient_mismatch'); end if;
 ns:=f.status;
 if p_status='processed' then ns:='processed'; elsif p_status='failed' and f.status<>'processed' then ns:='failed'; elsif p_status='created' and f.status='requested' then ns:='created'; end if;
 update seller_payment_transfers set razorpay_transfer_id=coalesce(razorpay_transfer_id,p_trf),status=ns,settlement_status=coalesce(p_settlement,settlement_status),recipient_settlement_id=coalesce(p_settlement_id,recipient_settlement_id),
  amount_reversed_paise=least(amount_paise,greatest(amount_reversed_paise,coalesce(p_reversed,0))),failure_description=case when ns='failed' then left(coalesce(p_error,failure_description),200) else failure_description end,
  processed_at=case when ns='processed' then coalesce(processed_at,now()) else processed_at end,settled_at=case when p_settlement='settled' then coalesce(settled_at,now()) else settled_at end where id=f.id;
 return jsonb_build_object('status','applied','transfer_status',ns);
end $$;

-- Refunds: reserve first (one row per request id, under a row lock), then call Razorpay, then finish. Safe to retry.
create or replace function sp_refund_begin(p_user uuid,p_tx uuid,p_amount bigint,p_request text,p_reason text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c uuid:=sp_client_any(p_user); t seller_payment_transactions%rowtype; ex seller_payment_refunds%rowtype; pend bigint; lft bigint; rev boolean;
begin
 if p_request is null or p_request !~ '^[A-Za-z0-9_-]{8,64}$' then raise exception 'Invalid request id'; end if;
 select * into t from seller_payment_transactions where id=p_tx and client_id=c for update;
 if not found then raise exception 'NOT_YOUR_TRANSACTION'; end if;
 select * into ex from seller_payment_refunds where request_id=p_request for update;
 if found then
  if ex.transaction_id<>t.id or ex.amount_paise<>p_amount then raise exception 'Invalid request id'; end if;
  return jsonb_build_object('state','existing','refund_status',ex.status,'razorpay_refund_id',ex.razorpay_refund_id,'payment_id',t.razorpay_payment_id,'reverse',ex.reverse_transfer);
 end if;
 if t.status not in('paid','partially_refunded') or t.razorpay_payment_id is null then return jsonb_build_object('state','not_refundable'); end if;
 select coalesce(sum(amount_paise),0) into pend from seller_payment_refunds where transaction_id=t.id and status in('pending','requested');
 lft:=t.amount_paise-t.refunded_paise-pend;
 if p_amount is null or p_amount<100 or p_amount>lft then return jsonb_build_object('state','invalid_amount','left',lft); end if;
 rev:=exists(select 1 from seller_payment_transfers where transaction_id=t.id and status in('created','processed'));
 insert into seller_payment_refunds(client_id,transaction_id,request_id,amount_paise,reverse_transfer,reason,requested_by) values(c,t.id,p_request,p_amount,rev,left(p_reason,200),p_user);
 perform sp_audit(c,p_user,'seller_refund_requested',jsonb_build_object('tx',t.id,'amount',p_amount,'request',p_request));
 return jsonb_build_object('state','reserved','payment_id',t.razorpay_payment_id,'reverse',rev);
end $$;
create or replace function sp_refund_apply(p_tx uuid,p_refund_pk uuid) returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare tot bigint; t seller_payment_transactions%rowtype;
begin select * into t from seller_payment_transactions where id=p_tx for update;
 select coalesce(sum(amount_paise),0) into tot from seller_payment_refunds where transaction_id=p_tx and status='processed';
 update seller_payment_transactions set refunded_paise=least(tot,amount_paise),status=case when tot>=amount_paise then 'refunded' else 'partially_refunded' end,updated_at=now() where id=p_tx;
 perform sp_audit(t.client_id,null,'seller_payment_refunded',jsonb_build_object('tx',p_tx,'total_refunded',least(tot,t.amount_paise))); end $$;
create or replace function sp_refund_finish(p_request text,p_refund text,p_status text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare txid uuid; r seller_payment_refunds%rowtype; o seller_payment_refunds%rowtype;
begin select transaction_id into txid from seller_payment_refunds where request_id=p_request;
 if txid is null then return jsonb_build_object('status','unknown_request'); end if;
 perform 1 from seller_payment_transactions where id=txid for update;
 select * into r from seller_payment_refunds where request_id=p_request for update;
 select * into o from seller_payment_refunds where razorpay_refund_id=p_refund and id<>r.id for update;
 if found then delete from seller_payment_refunds where id=r.id; update seller_payment_refunds set request_id=p_request,requested_by=r.requested_by where id=o.id; r:=o; r.request_id:=p_request;
 else update seller_payment_refunds set razorpay_refund_id=p_refund,status=case when status='processed' then status else 'pending' end where id=r.id; end if;
 if p_status='processed' then update seller_payment_refunds set status='processed' where request_id=p_request and status<>'processed'; perform sp_refund_apply(txid,null); return jsonb_build_object('status','applied'); end if;
 return jsonb_build_object('status','recorded','refund_status','pending'); end $$;
create or replace function sp_refund_abort(p_request text,p_reason text) returns void language sql security definer set search_path=public,pg_temp as $$update seller_payment_refunds set status='failed',failure_reason=left(p_reason,200) where request_id=p_request and status='requested'$$;
create or replace function sp_refund_event(p_payment text,p_refund text,p_amount bigint,p_status text,p_request text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare t seller_payment_transactions%rowtype; rr seller_payment_refunds%rowtype; hit boolean;
begin
 if p_status not in('pending','processed','failed') then return jsonb_build_object('status','invalid_status'); end if;
 select * into t from seller_payment_transactions where razorpay_payment_id=p_payment for update;
 if not found then return jsonb_build_object('status','unknown_payment'); end if;
 select * into rr from seller_payment_refunds where razorpay_refund_id=p_refund for update; hit:=found;
 if not hit and p_request is not null then select * into rr from seller_payment_refunds where request_id=p_request and transaction_id=t.id and razorpay_refund_id is null for update; hit:=found; end if;
 if hit then
  if rr.transaction_id<>t.id then return jsonb_build_object('status','mismatch'); end if;
  if rr.status='processed' then return jsonb_build_object('status','duplicate'); end if;
  if rr.status='failed' and p_status<>'processed' then return jsonb_build_object('status','duplicate'); end if;
  update seller_payment_refunds set razorpay_refund_id=p_refund,status=p_status,amount_paise=p_amount where id=rr.id;
 else insert into seller_payment_refunds(client_id,transaction_id,request_id,amount_paise,status,reverse_transfer,reason,razorpay_refund_id) values(t.client_id,t.id,coalesce(p_request,'ext-'||p_refund),p_amount,p_status,false,'Refund made outside TAQVION',p_refund); end if;
 if p_status='processed' then perform sp_refund_apply(t.id,null); return jsonb_build_object('status','applied'); end if;
 return jsonb_build_object('status','recorded','refund_status',p_status);
end $$;
create or replace function sp_claim_event(p_id text,p_type text,p_payload jsonb) returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare n int; pa timestamptz; ra timestamptz; k text:=left(p_id,120);
begin insert into seller_payment_webhook_events(event_id,type,payload) values(k,left(p_type,60),p_payload) on conflict do nothing; get diagnostics n=row_count;
 if n=1 then return 'new'; end if;
 select processed_at,received_at into pa,ra from seller_payment_webhook_events where event_id=k for update;
 if pa is not null then return 'done'; end if;
 if ra>now()-interval '30 seconds' then return 'busy'; end if;
 update seller_payment_webhook_events set received_at=now() where event_id=k; return 'retry'; end $$;
create or replace function sp_finish_event(p_id text) returns void language sql security definer set search_path=public,pg_temp as $$update seller_payment_webhook_events set processed_at=now() where event_id=left(p_id,120)$$;
create or replace function sp_release_event(p_id text) returns void language sql security definer set search_path=public,pg_temp as $$update seller_payment_webhook_events set received_at=now()-interval '1 hour' where event_id=left(p_id,120) and processed_at is null$$;
create or replace function sp_expire_orders() returns int language plpgsql security definer set search_path=public,pg_temp as $$
declare n int; begin update seller_payment_transactions set status='expired',updated_at=now() where status='created' and created_at<now()-interval '30 minutes'; get diagnostics n=row_count; return n; end $$;

do $$ declare f text; begin
 foreach f in array array['sp_audit(uuid,uuid,text,jsonb)','sp_client_any(uuid)','sp_client_of(uuid)','sp_onboarding_start(uuid,uuid,jsonb)','sp_onboarding_finish(uuid,text,text,text,text,text,text,text,text,text,text,text)','sp_onboarding_fail(uuid,text,text)','sp_account_for_sync(uuid)','sp_account_sync(text,text,text,text,jsonb,timestamptz)','sp_set_enabled(uuid,boolean)','sp_prepare_order(uuid,uuid,text)','sp_attach_order(uuid,text)','sp_fail_tx(uuid,text)','sp_tx_for_user(uuid,uuid,text)','sp_tx_by_order(text)','sp_record_capture(text,text,bigint,text)','sp_record_failure(text,text,text)','sp_transfer_claim(uuid)','sp_transfer_result(uuid,text,text,text,text)','sp_transfer_event(text,text,text,text,text,text,bigint,text)','sp_refund_begin(uuid,uuid,bigint,text,text)','sp_refund_apply(uuid,uuid)','sp_refund_finish(text,text,text)','sp_refund_abort(text,text)','sp_refund_event(text,text,bigint,text,text)','sp_claim_event(text,text,jsonb)','sp_finish_event(text)','sp_release_event(text)','sp_expire_orders()'] loop
  execute format('revoke all on function %s from public,anon,authenticated',f);
  if exists(select 1 from pg_roles where rolname='service_role') then execute format('grant execute on function %s to service_role',f); end if;
 end loop; end $$;
