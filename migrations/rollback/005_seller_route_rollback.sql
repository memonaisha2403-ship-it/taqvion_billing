-- Rollback for 005_seller_route.sql. Removes ONLY objects created by 005. Existing tables, data, functions and policies are untouched.
-- WARNING: this deletes all seller payment records (accounts, transactions, transfers, refunds, audit). Export them first if you need them.
-- ERP payment rows already written into the existing "payments" table by completed seller payments are NOT removed (they are real receipts).
drop view if exists v_seller_payments_founder;
do $$ declare r record; begin
 for r in select p.oid::regprocedure as sig from pg_proc p where p.pronamespace='public'::regnamespace and p.proname like 'sp\_%' loop execute 'drop function if exists '||r.sig||' cascade'; end loop; end $$;
drop table if exists seller_payment_audit_logs, seller_payment_webhook_events, seller_payment_refunds, seller_payment_transfers, seller_payment_transactions, seller_payment_onboarding, seller_payment_accounts cascade;
