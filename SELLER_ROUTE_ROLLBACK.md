# Seller payments (Razorpay Route): rollback plan

Nothing existing was modified by this feature, so rolling back never needs a restore of existing data. Choose the lightest step that solves the problem.

## Level 1: stop taking payments (seconds, fully reversible)
`update seller_payment_accounts set payments_enabled=false;` New orders are refused immediately. Payments already captured keep being recorded and transferred by webhooks.

## Level 2: remove the screens and functions (minutes)
1. Redeploy the previous `index.html` (the version before this feature). The Razorpay payments and Seller payments menu items disappear. No other behaviour changes.
2. Undeploy the 7 functions: `supabase functions delete seller-razorpay-onboard` (repeat for account, status, order, transfer, refund, webhook).
3. Remove the seller webhook in the Razorpay dashboard and delete the secret: `supabase secrets unset RAZORPAY_SELLER_WEBHOOK_SECRET`.
Before step 2, check there are no payments in flight: `select count(*) from seller_payment_transactions where status='created' and created_at>now()-interval '1 hour';` and `select count(*) from seller_payment_transfers where status in('requested','failed');`. Handle those first (retry or refund) because without the functions nobody will complete them.

## Level 3: remove the database objects (only if you also want the tables gone)
1. EXPORT the seller tables first (they hold your only record of seller payments, transfers and refunds).
2. Run `migrations/rollback/005_seller_route_rollback.sql`. It drops only the 7 seller tables, the founder view and the 28 `sp_` functions. It was tested to restore the exact pre-005 schema.
3. ERP payment rows already written to the existing `payments` table by completed seller payments are real receipts and are NOT removed.

## What a rollback cannot undo
- Linked accounts created at Razorpay stay in Razorpay. Close or disable them there if needed.
- Money already transferred to sellers or settled stays where it is. Razorpay's balance and settlement rules decide what can be reversed.
- Refund requests that Razorpay already processed stay processed.

## Restore point
If anything unexpected happens, the pre-change backup from "Before anything else" in SELLER_ROUTE_SETUP.md is the final fallback.
