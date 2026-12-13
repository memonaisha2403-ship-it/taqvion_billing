-- TAQVION BILLING & INVENTORY SOFTWARE: run in Supabase SQL editor
create extension if not exists pgcrypto;
create table plans(id uuid primary key default gen_random_uuid(),name text unique not null,price_month numeric not null,price_year numeric,trial_days int default 0,max_users int default 5,active bool default true);
insert into plans(name,price_month,price_year) values('Basic',500,5000),('Standard',600,6000);
create table businesses(id uuid primary key default gen_random_uuid(),name text not null,gstin text,address text,phone text,logo_url text,invoice_prefix text default 'INV',status text default 'active' check(status in('active','suspended','deactivated')),grace_days int default 7,created_at timestamptz default now());
create table profiles(id uuid primary key references auth.users on delete cascade,role text not null default 'client' check(role in('founder','client')),business_id uuid references businesses on delete cascade,full_name text);
create table subscriptions(id uuid primary key default gen_random_uuid(),business_id uuid unique references businesses on delete cascade,plan_id uuid references plans,starts_on date default current_date,ends_on date not null,discount_pct numeric default 0);
create table customers(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,name text not null,phone text,gstin text,address text,credit_limit numeric default 0,created_at timestamptz default now());
create table suppliers(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,name text not null,phone text,gstin text,address text,created_at timestamptz default now());
create table warehouses(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,name text not null);
create table products(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,name text not null,sku text,barcode text,category text,brand text,unit text default 'pcs',sale_rate numeric default 0,cost_rate numeric default 0,gst_pct numeric default 0,stock numeric default 0,reorder_level numeric default 0,expiry date,batch text,created_at timestamptz default now(),unique(business_id,sku));
create table invoices(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,doc_type text not null check(doc_type in('quotation','sale','purchase','credit_note','debit_note')),number text not null,customer_id uuid references customers,supplier_id uuid references suppliers,is_gst bool default true,is_igst bool default false,issue_date date default current_date,due_date date,subtotal numeric default 0,cgst numeric default 0,sgst numeric default 0,igst numeric default 0,total numeric default 0,paid_amount numeric default 0,status text default 'unpaid' check(status in('paid','partial','unpaid')),created_at timestamptz default now(),unique(business_id,number));
create table invoice_items(id uuid primary key default gen_random_uuid(),invoice_id uuid not null references invoices on delete cascade,business_id uuid not null references businesses on delete cascade,product_id uuid references products,description text,qty numeric,unit text,rate numeric,discount_pct numeric default 0,gst_pct numeric default 0,amount numeric);
create table inventory_transactions(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,product_id uuid references products,kind text,qty numeric,ref_invoice uuid,created_at timestamptz default now());
create table payments(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,invoice_id uuid not null references invoices on delete cascade,amount numeric not null check(amount>0),paid_on date default current_date,method text,note text);
create table reminders(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,invoice_id uuid references invoices,channel text,note text,created_at timestamptz default now());
create table notifications(id uuid primary key default gen_random_uuid(),business_id uuid references businesses on delete cascade,title text,body text,created_at timestamptz default now());
create table audit_logs(id uuid primary key default gen_random_uuid(),actor uuid,business_id uuid,action text,detail jsonb,created_at timestamptz default now());
create index on invoices(business_id,issue_date);create index on invoices(business_id,status);create index on products(business_id);create index on customers(business_id);create index on payments(invoice_id);

create function is_founder() returns bool language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=auth.uid() and role='founder')$$;
-- tenant id, only while business is active and within subscription + grace
create function my_biz() returns uuid language sql stable security definer set search_path=public as $$
select p.business_id from profiles p join businesses b on b.id=p.business_id join subscriptions s on s.business_id=b.id
where p.id=auth.uid() and b.status='active' and current_date<=s.ends_on+b.grace_days$$;

do $$ declare t text; begin
foreach t in array array['customers','suppliers','warehouses','products','invoices','invoice_items','inventory_transactions','payments','reminders','notifications'] loop
execute format('alter table %I enable row level security',t);
execute format('create policy t_all on %I for all using(business_id=my_biz() or is_founder()) with check(business_id=my_biz())',t);
end loop; end $$;
alter table plans enable row level security;create policy p_r on plans for select using(auth.uid() is not null);create policy p_w on plans for all using(is_founder()) with check(is_founder());
alter table businesses enable row level security;create policy b_r on businesses for select using(id=(select business_id from profiles where id=auth.uid()) or is_founder());create policy b_w on businesses for all using(is_founder()) with check(is_founder());
create policy b_own on businesses for update using(id=my_biz()) with check(id=my_biz());
alter table subscriptions enable row level security;create policy s_r on subscriptions for select using(business_id=(select business_id from profiles where id=auth.uid()) or is_founder());create policy s_w on subscriptions for all using(is_founder()) with check(is_founder());
alter table profiles enable row level security;create policy pr_r on profiles for select using(id=auth.uid() or is_founder());create policy pr_w on profiles for all using(is_founder()) with check(is_founder());
alter table audit_logs enable row level security;create policy a_r on audit_logs for select using(is_founder());

-- server-side invoice calculation and stock update (client never sends totals)
create function create_invoice(p_type text,p_party uuid,p_gst bool,p_igst bool,p_due date,p_items jsonb) returns uuid language plpgsql security definer set search_path=public as $$
declare b uuid:=my_biz(); inv uuid; n int; it jsonb; amt numeric; tx numeric; st numeric:=0; tt numeric:=0; g numeric; pr text; pid uuid;
begin
if b is null then raise exception 'Account inactive'; end if;
select count(*)+1 into n from invoices where business_id=b and doc_type=p_type;
select coalesce(invoice_prefix,'INV') into pr from businesses where id=b;
insert into invoices(business_id,doc_type,number,customer_id,supplier_id,is_gst,is_igst,due_date)
values(b,p_type,pr||'-'||upper(left(p_type,3))||'-'||lpad(n::text,5,'0'),case when p_type in('sale','quotation','credit_note') then p_party end,case when p_type in('purchase','debit_note') then p_party end,p_gst,p_igst,p_due) returning id into inv;
for it in select * from jsonb_array_elements(p_items) loop
 pid:=(it->>'product_id')::uuid;
 if (it->>'qty')::numeric<=0 then raise exception 'Quantity must be positive'; end if;
 select coalesce(gst_pct,0) into g from products where id=pid and business_id=b;
 if not found then raise exception 'Unknown product'; end if;
 if not p_gst then g:=0; end if;
 amt:=(it->>'qty')::numeric*(it->>'rate')::numeric*(1-coalesce((it->>'discount_pct')::numeric,0)/100);
 tx:=amt*g/100; st:=st+amt; tt:=tt+tx;
 insert into invoice_items(invoice_id,business_id,product_id,description,qty,unit,rate,discount_pct,gst_pct,amount)
 select inv,b,pid,name,(it->>'qty')::numeric,unit,(it->>'rate')::numeric,coalesce((it->>'discount_pct')::numeric,0),g,amt from products where id=pid;
 if p_type in('sale','purchase','credit_note','debit_note') then
  update products set stock=stock+(case when p_type in('purchase','credit_note') then 1 else -1 end)*(it->>'qty')::numeric where id=pid;
  insert into inventory_transactions(business_id,product_id,kind,qty,ref_invoice) values(b,pid,p_type,(it->>'qty')::numeric,inv);
 end if;
end loop;
update invoices set subtotal=round(st,2),cgst=case when p_igst then 0 else round(tt/2,2) end,sgst=case when p_igst then 0 else round(tt/2,2) end,igst=case when p_igst then round(tt,2) else 0 end,total=round(st+tt,2) where id=inv;
insert into audit_logs(actor,business_id,action,detail) values(auth.uid(),b,'create_invoice',jsonb_build_object('id',inv));
return inv; end $$;

create function sync_payment() returns trigger language plpgsql security definer set search_path=public as $$
begin update invoices i set paid_amount=(select coalesce(sum(amount),0) from payments where invoice_id=i.id),
status=case when (select coalesce(sum(amount),0) from payments where invoice_id=i.id)>=i.total then 'paid' when (select coalesce(sum(amount),0) from payments where invoice_id=i.id)>0 then 'partial' else 'unpaid' end where i.id=new.invoice_id; return new; end $$;
create trigger trg_pay after insert on payments for each row execute function sync_payment();

-- Founder creates a client for an EXISTING auth user (create the user in Auth > Users first)
create function admin_create_client(p_email text,p_business text,p_plan uuid,p_months int) returns uuid language plpgsql security definer set search_path=public as $$
declare u uuid; b uuid;
begin if not is_founder() then raise exception 'Forbidden'; end if;
select id into u from auth.users where email=p_email; if u is null then raise exception 'Create the auth user first'; end if;
insert into businesses(name) values(p_business) returning id into b;
insert into subscriptions(business_id,plan_id,ends_on) values(b,p_plan,current_date+p_months*30);
insert into profiles(id,role,business_id) values(u,'client',b) on conflict(id) do update set business_id=b,role='client';
insert into audit_logs(actor,business_id,action) values(auth.uid(),b,'create_client'); return b; end $$;
-- Founder bootstrap (run once after creating your founder user in Auth):
-- insert into profiles(id,role) select id,'founder' from auth.users where email='YOUR_FOUNDER_EMAIL';
