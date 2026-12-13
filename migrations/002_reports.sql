-- 002: reporting. Backward compatible: adds only, deletes nothing.
alter table invoice_items add column if not exists cost_rate numeric;
create or replace function set_item_cost() returns trigger language plpgsql security definer set search_path=public as $$
begin if new.cost_rate is null then select cost_rate into new.cost_rate from products where id=new.product_id; end if; return new; end $$;
drop trigger if exists trg_item_cost on invoice_items;
create trigger trg_item_cost before insert on invoice_items for each row execute function set_item_cost();
-- historical rows get the product's current cost (best available; true historical cost was never stored)
update invoice_items it set cost_rate=p.cost_rate from products p where p.id=it.product_id and it.cost_rate is null;
create table if not exists expenses(id uuid primary key default gen_random_uuid(),business_id uuid not null references businesses on delete cascade,category text not null,amount numeric not null check(amount>0),spent_on date default current_date,note text,created_at timestamptz default now());
create index if not exists expenses_biz_date on expenses(business_id,spent_on);
alter table expenses enable row level security;
drop policy if exists t_all on expenses;
create policy t_all on expenses for all using(business_id=my_biz() or is_founder()) with check(business_id=my_biz());

-- Runs as the caller (security invoker) so Row Level Security isolates tenants.
create or replace function report(p_kind text,p_from date default current_date,p_to date default current_date,p_party uuid default null,p_product uuid default null) returns json language plpgsql stable security invoker set search_path=public as $$
declare r json;
begin
if p_kind='sales' then
 select coalesce(json_agg(row_to_json(q) order by q.date,q.number),'[]') into r from (select i.issue_date "date",i.number,i.doc_type "type",c.name party,z.s*i.subtotal taxable,z.s*i.cgst cgst,z.s*i.sgst sgst,z.s*i.igst igst,z.s*i.total total
  from invoices i cross join lateral(select case when i.doc_type='credit_note' then -1 else 1 end s) z left join customers c on c.id=i.customer_id
  where i.doc_type in('sale','credit_note') and i.issue_date between p_from and p_to and (p_party is null or i.customer_id=p_party)) q;
elsif p_kind='purchases' then
 select coalesce(json_agg(row_to_json(q) order by q.date,q.number),'[]') into r from (select i.issue_date "date",i.number,i.doc_type "type",c.name party,z.s*i.subtotal taxable,z.s*i.cgst cgst,z.s*i.sgst sgst,z.s*i.igst igst,z.s*i.total total
  from invoices i cross join lateral(select case when i.doc_type='debit_note' then -1 else 1 end s) z left join suppliers c on c.id=i.supplier_id
  where i.doc_type in('purchase','debit_note') and i.issue_date between p_from and p_to and (p_party is null or i.supplier_id=p_party)) q;
elsif p_kind='gst' then
 select coalesce(json_agg(json_build_object('section',q.section,'cgst',q.cgst,'sgst',q.sgst,'igst',q.igst,'total',q.total) order by q.o),'[]') into r from (
  with x as(select case when doc_type in('sale','credit_note') then 'Output' else 'Input' end side,case when doc_type in('credit_note','debit_note') then -1 else 1 end s,cgst,sgst,igst from invoices where doc_type in('sale','credit_note','purchase','debit_note') and is_gst and issue_date between p_from and p_to),
  g as(select side,sum(s*cgst) cgst,sum(s*sgst) sgst,sum(s*igst) igst from x group by side)
  select case side when 'Output' then 1 else 2 end o,side||' tax (net of returns)' section,cgst,sgst,igst,cgst+sgst+igst total from g
  union all select 3,'Net GST payable (output less input)',coalesce(sum(case when side='Output' then 1 else -1 end*cgst),0),coalesce(sum(case when side='Output' then 1 else -1 end*sgst),0),coalesce(sum(case when side='Output' then 1 else -1 end*igst),0),coalesce(sum(case when side='Output' then 1 else -1 end*(cgst+sgst+igst)),0) from g) q;
elsif p_kind='pnl' then
 select coalesce(json_agg(json_build_object('metric',m,'amount',a) order by o),'[]') into r from (
  with rev as(select coalesce(sum(case when doc_type='credit_note' then -subtotal else subtotal end),0) v from invoices where doc_type in('sale','credit_note') and issue_date between p_from and p_to),
  cogs as(select coalesce(sum((case when i.doc_type='credit_note' then -1 else 1 end)*it.qty*coalesce(it.cost_rate,p.cost_rate,0)),0) v from invoice_items it join invoices i on i.id=it.invoice_id left join products p on p.id=it.product_id where i.doc_type in('sale','credit_note') and i.issue_date between p_from and p_to),
  ex as(select coalesce(sum(amount),0) v from expenses where spent_on between p_from and p_to),
  pu as(select coalesce(sum(case when doc_type='debit_note' then -subtotal else subtotal end),0) v from invoices where doc_type in('purchase','debit_note') and issue_date between p_from and p_to),
  co as(select coalesce(sum(pm.amount),0) v from payments pm join invoices i on i.id=pm.invoice_id where i.doc_type='sale' and pm.paid_on between p_from and p_to),
  sp as(select coalesce(sum(pm.amount),0) v from payments pm join invoices i on i.id=pm.invoice_id where i.doc_type='purchase' and pm.paid_on between p_from and p_to)
  select * from(values(1,'Revenue (net of discounts and credit notes, excl. GST)',(select v from rev)),(2,'Cost of goods sold (units sold at cost, net of returns)',(select v from cogs)),(3,'Gross profit',(select v from rev)-(select v from cogs)),(4,'Operating expenses',(select v from ex)),(5,'Net profit',(select v from rev)-(select v from cogs)-(select v from ex)),(6,'Memo: purchases (stock bought, not an expense until sold)',(select v from pu)),(7,'Memo: customer collections (cash received)',(select v from co)),(8,'Memo: supplier payments (cash paid)',(select v from sp))) t(o,m,a)) q;
elsif p_kind in('stock','lowstock') then
 select coalesce(json_agg(row_to_json(q) order by q.name),'[]') into r from (select name,sku,category,unit,stock,cost_rate cost,round(stock*cost_rate,2) value,sale_rate,reorder_level,expiry,batch from products where (p_product is null or id=p_product) and (p_kind='stock' or stock<=reorder_level)) q;
elsif p_kind in('cust_out','sup_pay') then
 select coalesce(json_agg(row_to_json(q) order by q.outstanding desc),'[]') into r from (select party,phone,billed,returns,settled,billed-returns-settled outstanding from (
  select c.name party,c.phone,coalesce(sum(case when i.doc_type in('sale','purchase') then i.total end),0) billed,coalesce(sum(case when i.doc_type in('credit_note','debit_note') then i.total end),0) returns,coalesce(sum(case when i.doc_type in('sale','purchase') then i.paid_amount end),0) settled
  from (select id,name,phone,'c' k from customers where p_kind='cust_out' union all select id,name,phone,'s' from suppliers where p_kind='sup_pay') c
  left join invoices i on i.business_id is not null and ((c.k='c' and i.customer_id=c.id) or (c.k='s' and i.supplier_id=c.id)) and i.doc_type<>'quotation'
  where p_party is null or c.id=p_party group by c.id,c.name,c.phone) a where billed-returns-settled<>0) q;
elsif p_kind='collections' then
 select coalesce(json_agg(row_to_json(q) order by q.date),'[]') into r from (select pm.paid_on "date",i.number invoice,coalesce(c.name,s.name) party,case when i.doc_type='sale' then 'Received' else 'Paid' end direction,pm.method,pm.amount from payments pm join invoices i on i.id=pm.invoice_id left join customers c on c.id=i.customer_id left join suppliers s on s.id=i.supplier_id where pm.paid_on between p_from and p_to and (p_party is null or i.customer_id=p_party or i.supplier_id=p_party)) q;
elsif p_kind='products' then
 select coalesce(json_agg(row_to_json(q) order by q.revenue desc),'[]') into r from (select name,sku,qty,revenue,cost,revenue-cost profit from (select p.name,p.sku,sum(z.s*it.qty) qty,sum(z.s*it.amount) revenue,sum(z.s*it.qty*coalesce(it.cost_rate,p.cost_rate,0)) cost from invoice_items it join invoices i on i.id=it.invoice_id cross join lateral(select case when i.doc_type='credit_note' then -1 else 1 end s) z join products p on p.id=it.product_id where i.doc_type in('sale','credit_note') and i.issue_date between p_from and p_to and (p_product is null or p.id=p_product) group by p.id,p.name,p.sku) a) q;
else raise exception 'Unknown report %',p_kind; end if;
return r; end $$;
