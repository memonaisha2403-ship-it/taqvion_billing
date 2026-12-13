# Phase 2 setup and deployment (hardened)

Secrets (Razorpay key secret, webhook secret, Supabase service role key) live only in Supabase secrets. Never put them in `index.html`, GitHub or chat.

## Order matters
1. **Database first.** In the Supabase SQL editor run, in this order: `migrations/003_razorpay.sql`, then `migrations/004_razorpay_hardening.sql`. Both are safe to run twice. If 003 is already applied, just run 004. Run `tests/verify_supabase_p2.sql`: every row must show `true`.
2. **Razorpay Test Mode.** Create test API keys and your own long random webhook secret (at least 16 characters, different from the key secret).
3. **Secrets** (Supabase CLI: `supabase login`, `supabase link --project-ref YOUR_REF`):
   `supabase secrets set RAZORPAY_KEY_ID=rzp_test_xxx RAZORPAY_KEY_SECRET=xxx RAZORPAY_WEBHOOK_SECRET=your_webhook_secret`
   Optional but recommended once your site address is final: `supabase secrets set ALLOWED_ORIGIN=https://your-app.vercel.app`.
   The functions refuse to run (they answer "not configured" and log the reason) if: the key id is not `rzp_test_...` or `rzp_live_...`; the key secret is shorter than 12 characters; the webhook secret is shorter than 8 characters, contains spaces, or equals the key secret.
4. **Deploy the functions** from this folder (the shared files in `_shared` are bundled automatically):
   `supabase functions deploy razorpay-api`
   `supabase functions deploy razorpay-webhook --no-verify-jwt`
5. **Razorpay webhook.** Settings, Webhooks, add `https://YOUR_REF.supabase.co/functions/v1/razorpay-webhook`, your webhook secret, and tick: payment.captured, payment.failed, order.paid, refund.created, refund.processed, refund.failed.
6. **Redeploy `index.html`** to Vercel (the Founder refund button now sends a request id so a retry can never double refund).
7. **Test in Test Mode:** one successful payment; one failed payment; a refund; then a refund while you briefly block the network or use Razorpay's dashboard to confirm only one refund exists after a retry.
8. **Optional daily jobs** (enable pg_cron): the two commented `cron.schedule` lines at the bottom of 003.

## How failures behave now
- Any outage (database, Razorpay, timeout) gives the user a friendly "try again" message and your function log gets the technical cause. Webhooks answer 503, so Razorpay retries them automatically for up to 24 hours; a retry is safe.
- A Founder refund that gets no answer from Razorpay shows "click Refund and enter the same amount again". The retry reuses the same request id and the same Razorpay idempotency key, so it cannot create a second refund. The refund amount stays reserved meanwhile.
- A payment that is captured but whose webhook or browser confirmation fails is activated by whichever arrives later. Verifying twice, or receiving the webhook twice, never extends twice.

## Monitoring (check weekly)
- Supabase, Logs, Edge Functions: search for `config_invalid`, `infrastructure_error`, `razorpay_unreachable`, `signature_mismatch`, `webhook_bad_signature`.
- `audit_logs` actions needing your attention: `payment_amount_mismatch`, `double_payment_needs_refund`, `refund_denied` (someone who is not the Founder tried to refund), `webhook_invalid_payload`.
- Refunds stuck in status `requested` for more than a day: retry them from the Payments page, or check the payment in Razorpay.

## Rotating a secret
Set the new value with `supabase secrets set ...`, redeploy both functions, update the webhook secret in the Razorpay dashboard at the same time. Rotate immediately if a secret was ever pasted anywhere public.

## Going live
Complete Razorpay KYC, set the live key id and secret, create a new live webhook with a new secret, make one small real payment and refund it, and keep Test Mode keys out of production.

## Business rules (unchanged)
Price is computed on the server; each paid month adds 30 days (yearly price for 12 months); a full refund removes the days that payment bought; manual suspension is never changed by payments; expired clients can still open Subscription and pay; subscription invoices show the amount charged only, so ask your accountant about GST.

## Upgrading from the earlier Phase 2 files
004 keeps the older refund function working (its new argument is optional), but deploy the new functions after running 004, not before.
