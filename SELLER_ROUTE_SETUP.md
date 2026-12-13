# Seller payments with Razorpay Route: deployment instructions

Each shopkeeper connects their OWN Razorpay linked account. Customer payments are collected on the TAQVION platform Razorpay account and 100% of each eligible payment is transferred to that shopkeeper's linked account. TAQVION commission is 0%.

**This feature is NOT production ready until Razorpay has approved Route for your platform account and the staging checks in step 9 pass with real Razorpay Test Mode credentials.** Nothing in this package has been run against real Razorpay, your Supabase project, or production.

## Before anything else
1. Take a full Supabase backup (Database, Backups) and note the restore point.
2. Do everything on a STAGING Supabase project first. Run no SQL on production without your explicit approval.
3. Existing files are unchanged: schema.sql and migrations 002 to 004, the subscription Razorpay functions, and their tests are byte-identical to before this feature. The only existing file edited is `index.html` (one menu line plus new views) and `supabase/config.toml` (one added block).

## 1. Razorpay side
- Ask Razorpay to enable **Route** and the **linked-account onboarding APIs** (composite account creation) for your platform account. Without this the onboarding function receives 401/403 and tells sellers it is unavailable.
- Create a SEPARATE webhook secret for the seller webhook (at least 16 characters, different from your key secret and from the subscription webhook secret).
- Decide with Razorpay who bears payment gateway fees and tax on payments that are transferred 100% to sellers. If the platform account bears them, a 0% commission means TAQVION pays the fees. Confirm this in writing before go-live and make sure sellers see the disclosure shown on their settings page.

## 2. Database (staging first)
Run `migrations/005_seller_route.sql` in the SQL editor. It only creates 7 new tables, 1 view and 28 server functions; it changes nothing that exists. Then run `tests/verify_supabase_seller.sql`: every row must show `true`. Re-running 005 is safe.

**Warning:** never run `tests/test_phase1.sql` (or any file under `tests/` other than the `verify_supabase*.sql` scripts) on a real Supabase project. Those are local test scripts and `test_phase1.sql` blanket-grants function permissions to browser roles, which would undo the protection on every server function. If `verify_supabase_seller.sql` ever shows `false` on the row "browser roles can call no seller function", that is the likely cause: re-run the permission block at the end of 005 (it revokes and re-grants correctly).

## 3. Secrets (Supabase CLI)
Your existing platform keys are reused. Add the new seller webhook secret:
`supabase secrets set RAZORPAY_SELLER_WEBHOOK_SECRET=your_new_secret`
(Existing: RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET. Supabase provides SUPABASE_URL and the service role key to functions. Optional: ALLOWED_ORIGIN.) The functions refuse to run and answer "not configured" if a secret is missing, too short, or reused.

## 4. Deploy the 7 functions
```
supabase functions deploy seller-razorpay-onboard
supabase functions deploy seller-razorpay-account
supabase functions deploy seller-razorpay-status
supabase functions deploy seller-razorpay-order
supabase functions deploy seller-razorpay-transfer
supabase functions deploy seller-razorpay-refund
supabase functions deploy seller-razorpay-webhook --no-verify-jwt
```
Existing `razorpay-api` and `razorpay-webhook` are not touched.

## 5. Webhook in Razorpay
Add a NEW webhook URL `https://YOUR_REF.supabase.co/functions/v1/seller-razorpay-webhook` with the seller webhook secret and these events: payment.captured, payment.failed, order.paid, transfer.processed, transfer.failed, settlement.processed, product.route.activated, product.route.under_review, product.route.needs_clarification, refund.created, refund.processed, refund.failed. Keep the existing subscription webhook as it is; both can receive the same payment events and each ignores payments that are not its own.

## 6. Frontend
Redeploy `index.html`. Clients get **Razorpay payments** in their menu; the Founder gets **Seller payments**.

## 7. How a seller goes live
1. Seller opens Razorpay payments, completes Connect account (details go straight to Razorpay; TAQVION stores only the Razorpay account id, status and a masked hint).
2. Razorpay reviews. The status updates by webhook or the Refresh button. Payments cannot be switched on before the status is Active.
3. Seller switches payments on, then uses Collect via Razorpay on any unpaid invoice.

## 8. What happens on each payment
Order amount is read from the ERP invoice balance on the server. After payment the server checks the signature, asks Razorpay for the payment, requires captured, INR and the exact order amount, then records the ERP payment (the invoice becomes paid) and transfers 100% of the amount to that seller's linked account. Transfer and settlement status update from webhooks and from Refresh. Retries, duplicates and delayed webhooks are safe.

## 9. Staging checks you must run with real Test Mode credentials (not done by me)
1. Create a Route linked account through the Connect form with Razorpay test details; confirm it appears in the Razorpay dashboard with the reference id shown in `seller_payment_accounts`.
2. Move it to activated in Razorpay Test Mode; confirm the status changes in the app.
3. Pay one invoice with a test card; confirm the transfer to the linked account in the dashboard, the invoice turns paid, and the history shows the transfer.
4. Fail a payment; close the payment window; confirm nothing is recorded and a retry reopens the same order.
5. Refund part of a payment; confirm the transfer is reversed (reverse_all) and the totals update. Try refunding after settlement and confirm the app reports that it could not be processed.
6. Confirm settlement status changes after Razorpay settles.
7. Send the same webhook twice from the Razorpay dashboard; confirm nothing doubles.
8. Connect two sellers and confirm each payment reaches only its own seller.
Compare each Razorpay response with the field names the code reads (see "Unverified against live Razorpay" in the test report) and tell me about any difference.

## Monitoring
Function logs: search `config_invalid`, `infrastructure_error`, `razorpay_unreachable`, `signature_mismatch`, `webhook_bad_signature`, `transfer_unconfirmed`. In `seller_payment_audit_logs` watch `seller_amount_mismatch`, `seller_double_payment_needs_refund`, `seller_account_mismatch`, `seller_transfer_blocked_recipient_changed`, `seller_transfer_recipient_mismatch`, `seller_webhook_invalid_payload`. The Founder Seller payments page shows failed and pending transfers per seller.

## Emergency stop
`update seller_payment_accounts set payments_enabled=false;` stops all new orders immediately. See SELLER_ROUTE_ROLLBACK.md for the full rollback.
