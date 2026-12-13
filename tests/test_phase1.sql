\set ON_ERROR_STOP off
create function ck(n text,got numeric,want numeric) returns void language plpgsql as $$begin if got is not distinct from want then raise notice 'PASS % = %',n,got; else raise notice 'FAIL % got % want %',n,got,want; end if; end$$;
create function pnl(m text) returns numeric language sql as $$select (e->>'amount')::numeric from json_array_elements(report('pnl',current_date-1,current_date+1)) e where e->>'metric' like m||'%'$$;
create function row1(k text,col text,rowmatch text default null) returns numeric language sql as $$select (e->>col)::numeric from json_array_elements(report(k,current_date-1,current_date+1)) e where rowmatch is null or e::text like '%'||rowmatch||'%' limit 1$$;
grant usage on schema public to authenticated;grant all on all tables in schema public to authenticated;grant execute on all functions in schema public to authenticated;
insert into auth.users(email) values('a@x'),('b@x');
insert into businesses(name) values('A'),('B');
insert into subscriptions(business_id,plan_id,ends_on) select b.id,(select id from plans limit 1),current_date+30 from businesses b;
insert into profiles(id,role,business_id) select u.id,'client',b.id from auth.users u join businesses b on b.name=upper(left(u.email,1));
select id as ua from auth.users where email='a@x' \gset
select id as ub from auth.users where email='b@x' \gset
set role authenticated;
select set_config('app.uid',:'ua',false);
select my_biz() as ba \gset
with x as(insert into customers(business_id,name) values(:'ba','Cust') returning id) select id as cid from x \gset
with x as(insert into suppliers(business_id,name) values(:'ba','Sup') returning id) select id as sid from x \gset
with x as(insert into products(business_id,name,sku,sale_rate,cost_rate,gst_pct,stock,reorder_level) values(:'ba','Widget','W1',100,60,18,100,5) returning id) select id as pid from x \gset
select create_invoice('sale',:'cid',true,false,current_date+30,jsonb_build_array(jsonb_build_object('product_id',:'pid','qty',10,'rate',100,'discount_pct',10))) as s1 \gset
select create_invoice('sale',:'cid',true,true,current_date+30,jsonb_build_array(jsonb_build_object('product_id',:'pid','qty',1,'rate',100,'discount_pct',0))) as s2 \gset
select create_invoice('credit_note',:'cid',true,false,null,jsonb_build_array(jsonb_build_object('product_id',:'pid','qty',2,'rate',100))) as cn \gset
select create_invoice('purchase',:'sid',true,false,current_date+10,jsonb_build_array(jsonb_build_object('product_id',:'pid','qty',50,'rate',60))) as pu \gset
insert into payments(business_id,invoice_id,amount) values(:'ba',:'s1',500);
insert into expenses(business_id,category,amount) values(:'ba','Rent',100);
select ck('invoice status partial',(select (status='partial')::int from invoices where id=:'s1'),1);
select ck('invoice total 1062 (900 + 162 GST)',(select total from invoices where id=:'s1'),1062);
select ck('stock = 100-10+2-1+50',(select stock from products where id=:'pid'),141);
select ck('net revenue',pnl('Revenue'),800);
select ck('COGS net of returns',pnl('Cost of goods'),540);
select ck('gross profit',pnl('Gross'),260);
select ck('net profit (after expenses, purchases excluded)',pnl('Net profit'),160);
select ck('memo purchases',pnl('Memo: purchases'),3000);
select ck('memo collections',pnl('Memo: customer'),500);
select ck('GST output total',row1('gst','total','Output'),144);
select ck('GST output IGST',row1('gst','igst','Output'),18);
select ck('GST input total',row1('gst','total','Input'),540);
select ck('GST net payable',row1('gst','total','Net GST'),-396);
select ck('customer outstanding',row1('cust_out','outstanding'),444);
select ck('supplier payable',row1('sup_pay','outstanding'),3540);
select ck('stock valuation',row1('stock','value'),8460);
select ck('product net qty',row1('products','qty'),9);
select ck('product profit',row1('products','profit'),260);
select ck('sales report rows (3 docs)',json_array_length(report('sales',current_date-1,current_date+1))::numeric,3);
select ck('collections total',row1('collections','amount'),500);
select ck('yesterday-only range empty',json_array_length(report('sales',current_date-5,current_date-2))::numeric,0);
select ck('low stock empty',json_array_length(report('lowstock'))::numeric,0);
-- tenant isolation
select set_config('app.uid',:'ub',false);
select ck('B sees 0 invoices',(select count(*) from invoices),0);
select ck('B sees 0 customers',(select count(*) from customers),0);
select ck('B sales report empty',json_array_length(report('sales',current_date-1,current_date+1))::numeric,0);
select ck('B pnl revenue 0',pnl('Revenue'),0);
select set_config('t.ba',:'ba',false),set_config('t.pid',:'pid',false);
do $$ begin begin insert into customers(business_id,name) values(current_setting('t.ba')::uuid,'x'); raise notice 'FAIL cross-tenant insert allowed'; exception when others then raise notice 'PASS cross-tenant insert blocked'; end; end $$;
do $$ begin begin perform create_invoice('sale',null,true,false,null,jsonb_build_array(jsonb_build_object('product_id',current_setting('t.pid'),'qty',1,'rate',1))); raise notice 'FAIL B invoiced A product'; exception when others then raise notice 'PASS B cannot use A product (%)',sqlerrm; end; end $$;
select ck('B cannot read A report via party filter',json_array_length(report('sales',current_date-1,current_date+1,:'cid'))::numeric,0);
-- subscription expiry
reset role;
update subscriptions set ends_on=current_date-3 where business_id=:'ba';
set role authenticated;select set_config('app.uid',:'ua',false);
select ck('within 7-day grace: still active',(select count(*) from invoices),4);
reset role;update subscriptions set ends_on=current_date-8 where business_id=:'ba';set role authenticated;
select ck('after grace: data hidden',(select count(*) from invoices),0);
do $$ begin begin perform create_invoice('sale',null,true,false,null,'[]'); raise notice 'FAIL expired account created invoice'; exception when others then raise notice 'PASS expired account blocked (%)',sqlerrm; end; end $$;
