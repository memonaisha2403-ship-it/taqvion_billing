# TAQVION Phase 2 (Razorpay): Test Report

Statuses: **PASS** = ran and matched an independently calculated expectation. **FAIL** = ran and did not match. **NOT TESTED** = could not be run here; no claim is made.

## Verdict

348 automated checks pass and 0 fail. Razorpay itself was **simulated**, so Phase 2 is **not proven against the real Razorpay service**. It becomes fully verified only after you run the steps in `SETUP_PHASE2.md` in Razorpay Test Mode and tell me the results. Phase 3 has NOT been started.

## What was and was not tested

| Area | Status | Notes |
|---|---|---|
| Payment logic (order amount, signature, verification, webhooks, replays, refunds, failures, expiry) against a real PostgreSQL 16 database | PASS | 53 tests, Razorpay API simulated |
| Server functions running on the real Deno runtime with real supabase-js, real database behind a local stand-in for the Supabase endpoints | PASS | 16 checks, type-check also clean |
| Screens in a real browser (client renew and history, founder payments, refund, mobile, expired-client flow) | PASS | 20 tests; Razorpay popup replaced by a fake that follows Razorpay's callback format |
| Row Level Security on payment tables and blocked direct calls to payment functions | PASS | S01 to S08 plus Deno DN06 |
| Phase 1 regression (reports, exports, RLS, founder panel, mobile) | PASS | 118 + 49 + 30 browser tests, 30 export content checks, 32 database tests, all re-run with Phase 2 present |
| Re-applying migrations 002 and 003 a second time | PASS | No errors, no data changed |
| Real Razorpay: creating an order, the checkout popup, a real card or UPI payment | NOT TESTED | Needs your Razorpay test keys. I checked field names and the signature scheme against Razorpay's public documentation (HMAC-SHA256 of the raw body in X-Razorpay-Signature, unique x-razorpay-event-id, at-least-once and unordered delivery, unique receipt per order, X-Refund-Idempotency header), but did not call the live service |
| Real webhook delivery from Razorpay to your deployed function | NOT TESTED | Requires deployment |
| Real refund through Razorpay and its refund webhooks | NOT TESTED |  |
| Deploying the functions and setting secrets on your Supabase project; running migration 003 and tests/verify_supabase_p2.sql there | NOT TESTED | No access to your project |
| pg_cron daily jobs | NOT TESTED | The two job functions were tested directly (Y04, Y05); the schedule itself was not |
| Real phone or other browsers | NOT TESTED | Emulated phone in Chromium only |
| GST treatment of subscription invoices | NOT TESTED | Invoices show amount charged only; confirm with your accountant |

## Improvements found while testing and from Razorpay's documentation

- Refund calls now send Razorpay's idempotency header so a double click cannot refund twice, and refunds still pending count against the balance.
- The refund response no longer overwrites its own status field.
- A database or auth outage in either function now returns a clean error instead of crashing; Razorpay will retry the webhook.
- No real defects were found in the payment rules themselves: the test failures in this phase were mistakes in my test setup (missing table permissions in the test database, leftover test records, a wrong expected number format), fixed in the tests only.

## Behaviours to be aware of

- An order can be paid by more than one attempt. A second captured payment on an already paid order is stored, does not extend the subscription, and is logged as `double_payment_needs_refund` for you to refund.
- If Razorpay is unreachable at the moment of verification the client is told the payment is pending; the webhook then activates it.
- The old text "Contact TAQVION to renew." on the existing Subscription view still appears above the new Renew section. I did not change the existing view.
- Each tested scenario is listed below; the Razorpay popup in browser tests is a stand-in.


### Payment logic and database (53)

| ID | Status | Test | Detail |
|---|---|---|---|
| C01 | PASS | HMAC-SHA256 matches Node crypto reference (checkout signature) |  |
| C02 | PASS | safeEq rejects different length, different content, non-strings; accepts equal |  |
| O01 | PASS | Order amount is calculated on the server: Standard 1 month = 60000 paise, sent to Razorpay as INR with auto-capture |  |
| O02 | PASS | Client-supplied amount is ignored (tampered amount 1 has no effect) |  |
| O03 | PASS | 12 months uses the yearly price (600000 paise) |  |
| O04 | PASS | Subscription discount applied server-side (10 percent off = 54000) |  |
| O05 | PASS | Invalid months (0, 25, 1.5) rejected before any order is created |  |
| O06 | PASS | Founder (no business) and unknown plan are rejected |  |
| O07 | PASS | Deactivated business cannot create an order |  |
| O08 | PASS | Razorpay outage: order marked failed, client gets a retryable error |  |
| V01 | PASS | Wrong signature: nothing activated |  |
| V02 | PASS | Signature for a different payment id is rejected (cannot reuse another signature) |  |
| V03 | PASS | Valid signature but Razorpay says payment not captured: not activated, reported pending |  |
| V04 | PASS | Razorpay amount differs from order amount: rejected, not activated |  |
| V05 | PASS | Another client cannot verify (or activate) this client's order |  |
| V06 | PASS | Verified payment activates: plan set, ends_on = old end + 30 days, order paid, invoice TQ-SUB-000001 |  |
| V07 | PASS | Idempotent: verifying the same payment 5 more times does not extend again |  |
| V08 | PASS | Expired client who pays: new period starts today (not from the old past date) |  |
| V09 | PASS | Second payment on an already paid order is stored but does not extend, and is logged for refund |  |
| V10 | PASS | Razorpay unreachable during verify: reported pending, nothing activated |  |
| W01 | PASS | Webhook with bad signature rejected (401), tampered body rejected, missing signature rejected |  |
| W02 | PASS | Webhook not configured (no secret): refuses to process |  |
| W03 | PASS | Signed payment.captured activates subscription once |  |
| W04 | PASS | Replay of the same event id is ignored (no double extension) |  |
| W05 | PASS | Different event ids for the same payment (order.paid after payment.captured) extend only once |  |
| W06 | PASS | Race: verify and webhook for the same payment at the same time extend exactly once |  |
| W07 | PASS | Webhook with wrong amount is not applied (amount_mismatch logged) |  |
| W08 | PASS | Database error during processing: returns 500 so Razorpay retries, and the retry then succeeds |  |
| W09 | PASS | payment.failed recorded: order failed with reason, no activation; later success on same order still activates |  |
| W10 | PASS | Late payment.failed event cannot undo a paid order |  |
| W11 | PASS | Failed-payment recovery: a new order after failure activates normally |  |
| F01 | PASS | Refund endpoint is founder only (client rejected, Razorpay never called) |  |
| F02 | PASS | Refund larger than the payment is rejected |  |
| F03 | PASS | Partial refund (10000) recorded; subscription period NOT reduced; status partially_refunded |  |
| F04 | PASS | Refund of the remaining 50000 marks payment refunded and removes the purchased 30 days |  |
| F05 | PASS | Refund webhook replay is idempotent (no second period removal) |  |
| F06 | PASS | Nothing left to refund: further refund rejected |  |
| F07 | PASS | Pending refund then refund.processed webhook completes it |  |
| F08 | PASS | Pending refund counts against the balance: a second refund exceeding what is left is rejected |  |
| F09 | PASS | Refund call carries an X-Refund-Idempotency key, identical for an identical repeated request |  |
| Y01 | PASS | Founder revenue view: gross 120000, refunded 20000, net 100000 paise (verified payments only) |  |
| Y02 | PASS | Revenue excludes failed and unverified attempts |  |
| Y03 | PASS | Subscription state: active, grace (within 7 days), expired (after grace) |  |
| Y04 | PASS | Renewal notices queued for expiring and expired accounts, and not duplicated on a second run |  |
| Y05 | PASS | Stale unpaid orders (older than 24h) are expired; recent ones untouched |  |
| S01 | PASS | Client A sees only its own orders and payments |  |
| S02 | PASS | Client B sees only its own orders and payments |  |
| S03 | PASS | Founder sees all payments |  |
| S04 | PASS | Client cannot insert, update or delete payment orders or payments directly |  |
| S05 | PASS | Client cannot call apply_payment, apply_refund, claim_event or prepare_order directly |  |
| S06 | PASS | Client cannot read webhook events (founder only) |  |
| S07 | PASS | Client B cannot read Client A refunds or payment_refunds |  |
| S08 | PASS | Secrets never appear in function output or stored events |  |

### Browser screens (20)

| ID | Status | Test | Detail |
|---|---|---|---|
| U01 | PASS | Client Subscription page shows existing plan info plus renew section with Basic and Standard |  |
| U02 | PASS | No Razorpay secret, webhook secret or service key appears anywhere in the page source |  |
| U03 | PASS | Closing the payment window: message shown, nothing activated |  |
| U04 | PASS | Failed card: message shows the reason, nothing activated, button usable again for retry |  |
| U05 | PASS | Forged signature from the browser: shown as not verified, nothing activated |  |
| U06 | PASS | Payment not yet captured: shown as pending, never as success, nothing activated |  |
| U07 | PASS | Successful payment: success message only after server verification; subscription extended by 30 days |  |
| U08 | PASS | Payment history lists the captured payment with invoice number TQ-SUB-000001 |  |
| U09 | PASS | Subscription invoice opens with invoice number, business, period and amount (Rs 600.00) |  |
| U10 | PASS | Clicking pay twice quickly does not create duplicate activation (one payment, one extension) |  |
| U11 | PASS | Client B payment history shows none of Client A payments |  |
| U12 | PASS | Founder dashboard: original cards intact plus Verified revenue card |  |
| U13 | PASS | Founder Payments page shows revenue cards and the verified payment with its invoice |  |
| U14 | PASS | Founder refund from the UI (blank = full): payment refunded, period removed, revenue net becomes 0 |  |
| U15 | PASS | Founder menu keeps Dashboard, Clients, Plans, Audit; client menu has no Payments & revenue item |  |
| U16 | PASS | Client cannot call refund through the API (founder only) |  |
| U17 | PASS | Mobile: renew controls fit the screen, no sideways page scroll |  |
| U18 | PASS | Mobile: a payment works by tap end to end (+30 days) |  |
| U19 | PASS | No JavaScript errors on client, founder and mobile pages |  |
| U20 | PASS | Expired beyond grace: data locked, Subscription still opens and shows Expired, verified payment restores access |  |

### Deno runtime (16)

| ID | Status | Test | Detail |
|---|---|---|---|
| DN01 | PASS | Deno: API preflight returns 200 with CORS headers |  |
| DN02 | PASS | Deno: API with no token rejected 401 |  |
| DN03 | PASS | Deno: API with forged token rejected 401 |  |
| DN04 | PASS | Deno: API unknown action 400 |  |
| DN05 | PASS | Deno: API verify with forged signature rejected (verified false) |  |
| DN06 | PASS | Deno: API client refund blocked, Founder only (403) |  |
| DN07 | PASS | Deno: API create-order with Razorpay unreachable fails cleanly (502) |  |
| DN08 | PASS | Deno: that failed order is marked failed in the database |  |
| DN09 | PASS | Deno: webhook GET rejected 405 |  |
| DN10 | PASS | Deno: webhook without signature 401 |  |
| DN11 | PASS | Deno: webhook with wrong signature 401 |  |
| DN12 | PASS | Deno: webhook valid signature 200 and payment applied |  |
| DN13 | PASS | Deno: webhook activated the subscription (+30 days) |  |
| DN14 | PASS | Deno: webhook replay of the same event id is a duplicate |  |
| DN15 | PASS | Deno: second event id for the same payment does not extend again |  |
| DN16 | PASS | Deno: subscription end date unchanged after both replays |  |

### Phase 1 regression on the final code

32 database tests PASS (fresh database with migrations 001, 002, 003). Browser: 118 + 49 + 30 PASS. Export file contents: 30 PASS.

