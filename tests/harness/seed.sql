insert into auth.users(email) values('a@x'),('b@x'),('f@x');
insert into businesses(name) values('Alpha Traders'),('Beta Stores');
insert into subscriptions(business_id,plan_id,ends_on) select id,(select id from plans where name='Basic'),current_date+60 from businesses;
insert into profiles(id,role,business_id) select u.id,'client',b.id from auth.users u join businesses b on (u.email='a@x' and b.name='Alpha Traders') or (u.email='b@x' and b.name='Beta Stores');
insert into profiles(id,role) select id,'founder' from auth.users where email='f@x';
select id as ua from auth.users where email='a@x' \gset
select id as ub from auth.users where email='b@x' \gset
select set_config('request.jwt.claims',json_build_object('sub',:'ua')::text,false);
set role authenticated;
select my_biz() as ba \gset
with x as(insert into customers(business_id,name,phone) values(:'ba','Cust One','9876543210') returning id) select id as c1 from x \gset
with x as(insert into customers(business_id,name,phone) values(:'ba','Cust Two','9123456780') returning id) select id as c2 from x \gset
with x as(insert into suppliers(business_id,name) values(:'ba','Supplier One') returning id) select id as s1 from x \gset
with x as(insert into suppliers(business_id,name) values(:'ba','Supplier Two') returning id) select id as s2 from x \gset
with x as(insert into products(business_id,name,sku,sale_rate,cost_rate,gst_pct,stock,reorder_level) values(:'ba','Widget','W1',100,60,18,100,5) returning id) select id as p1 from x \gset
with x as(insert into products(business_id,name,sku,sale_rate,cost_rate,gst_pct,stock,reorder_level) values(:'ba','Gizmo','G1',50,20,5,3,30) returning id) select id as p2 from x \gset
\set it1 '[{"product_id":"':p1'","qty":10,"rate":100,"discount_pct":10}]'
select create_invoice('sale',:'c1',true,false,current_date+30,:'it1'::jsonb) as s_1 \gset
select create_invoice('sale',:'c2',true,true,null,json_build_array(json_build_object('product_id',:'p2','qty',1,'rate',50))::jsonb) as s_2 \gset
select create_invoice('sale',:'c1',false,false,null,json_build_array(json_build_object('product_id',:'p1','qty',2,'rate',100))::jsonb) as s_3 \gset
select create_invoice('sale',:'c2',true,false,null,json_build_array(json_build_object('product_id',:'p1','qty',4,'rate',100))::jsonb) as s_4 \gset
select create_invoice('sale',:'c1',true,false,null,json_build_array(json_build_object('product_id',:'p2','qty',1,'rate',50))::jsonb) as s_5 \gset
select create_invoice('credit_note',:'c1',true,false,null,json_build_array(json_build_object('product_id',:'p1','qty',2,'rate',100))::jsonb) as cn1 \gset
select create_invoice('purchase',:'s1',true,false,null,json_build_array(json_build_object('product_id',:'p1','qty',50,'rate',60))::jsonb) as pu1 \gset
select create_invoice('purchase',:'s2',true,false,null,json_build_array(json_build_object('product_id',:'p2','qty',20,'rate',20))::jsonb) as pu2 \gset
select create_invoice('debit_note',:'s1',true,false,null,json_build_array(json_build_object('product_id',:'p1','qty',5,'rate',60))::jsonb) as dn1 \gset
select create_invoice('quotation',:'c1',true,false,null,json_build_array(json_build_object('product_id',:'p1','qty',1000,'rate',100))::jsonb) as q1 \gset
insert into payments(business_id,invoice_id,amount) values(:'ba',:'s_1',500),(:'ba',:'pu1',100);
insert into expenses(business_id,category,amount,spent_on) values(:'ba','Rent',100,current_date),(:'ba','Electricity',40,current_date-1),(:'ba','Old expense',999,current_date-400);
reset role;
update invoices set issue_date=current_date-1 where id in(:'s_2',:'dn1');
update invoices set issue_date=current_date-3 where id=:'s_3';
update invoices set issue_date=(date_trunc('month',current_date)-interval '1 month')::date+4 where id=:'s_4';
update invoices set issue_date=(date_trunc('month',current_date)-interval '1 month')::date+6 where id=:'pu2';
update invoices set issue_date=current_date-400 where id=:'s_5';
update payments set paid_on=current_date-1 where invoice_id=:'pu1';
select set_config('request.jwt.claims',json_build_object('sub',:'ub')::text,false);
set role authenticated;
select my_biz() as bb \gset
with x as(insert into customers(business_id,name) values(:'bb','Beta Cust') returning id) select id as bc from x \gset
with x as(insert into products(business_id,name,sku,sale_rate,cost_rate,gst_pct,stock,reorder_level) values(:'bb','Gadget','B1',100,70,18,50,5) returning id) select id as bp from x \gset
select create_invoice('sale',:'bc',true,false,null,json_build_array(json_build_object('product_id',:'bp','qty',3,'rate',100))::jsonb) as bs \gset
insert into expenses(business_id,category,amount) values(:'bb','Beta rent',77);
reset role;
\o /tmp/ids.json
select json_build_object('ua',:'ua','ub',:'ub','ba',:'ba','bb',:'bb','c1',:'c1','c2',:'c2','s1',:'s1','s2',:'s2','p1',:'p1','p2',:'p2','bc',:'bc','bp',:'bp','f',(select id from auth.users where email='f@x'));
