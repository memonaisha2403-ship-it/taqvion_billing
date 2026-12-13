-- Run this in the SQL editor of YOUR Supabase project AFTER running migrations/002_reports.sql. Read-only. Every row must show ok = true.
select 'invoice_items.cost_rate column exists' as check, exists(select 1 from information_schema.columns where table_schema='public' and table_name='invoice_items' and column_name='cost_rate') as ok
union all select 'expenses table exists with RLS enabled', coalesce((select relrowsecurity from pg_class where oid='public.expenses'::regclass),false)
union all select 'report() function exists and is SECURITY INVOKER (RLS applies)', exists(select 1 from pg_proc where proname='report' and pronamespace='public'::regnamespace and not prosecdef)
union all select 'cost trigger on invoice_items exists', exists(select 1 from pg_trigger where tgname='trg_item_cost')
union all select 'RLS enabled on every tenant table', not exists(select 1 from pg_class c where c.relnamespace='public'::regnamespace and c.relname in('customers','suppliers','warehouses','products','invoices','invoice_items','inventory_transactions','payments','reminders','notifications','expenses','businesses','subscriptions','profiles','audit_logs') and not c.relrowsecurity)
union all select 'no existing invoice item left without a cost snapshot', not exists(select 1 from invoice_items where cost_rate is null and product_id is not null);
