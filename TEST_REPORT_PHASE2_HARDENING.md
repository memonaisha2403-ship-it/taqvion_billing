# TAQVION Phase 2 Razorpay: Hardening Review and Test Report

Statuses: **PASS** = ran and matched an expected result. **FAIL** = ran and did not match. **NOT TESTED** = could not be run here; no claim is made.

## Verdict

400 automated checks pass, 0 fail. Razorpay itself is **still simulated**: I had no Razorpay Test Mode credentials, so nothing here proves behaviour against the real Razorpay service. Run `SETUP_PHASE2.md` in Test Mode to close that gap.

## Review findings and fixes

| # | Weakness found in the previous version | Fix | Proved by |
|---|---|---|---|
| 1 | Raw database errors (constraint names, auth failures) could be returned to callers | Only a fixed list of business messages is shown; everything else becomes a generic retryable 503 and the cause goes to the operator log with secrets redacted | H17, H21, Deno outage checks |
| 2 | No input validation on ids, signatures, amounts, month counts or request ids; ids went into Razorpay URLs | Strict format checks (uuid, Razorpay id charset and length, 64-hex signature, integer paise, integer months, request id pattern) | H03, H15, H16 |
| 3 | Webhook did not check currency | Captured payments must be INR; others recorded as invalid | H22 |
| 4 | Webhook stored the whole payload, including customer email and phone | Only ids and amounts are stored | H22, Deno |
| 5 | Two simultaneous deliveries of one event could both run | Claim with a 30 second in-progress state: 409 so Razorpay retries later | H05, H06 |
| 6 | Bad payloads would be retried by Razorpay for 24 hours | Malformed events answer 200 as invalid and are written to the audit log | H22 |
| 7 | Failures after claiming an event could leave it stuck | Event released for immediate retry; 503 with Retry-After | W08, H17, H19, Deno |
| 8 | Refund retry safety depended on a key that changed once a webhook arrived, so a retry could refund twice | Reserve first (one row per request id), then call Razorpay with a stable idempotency key, then finish. Webhooks can complete or merge the same row | H08, H09, H10, H12, H18, U21 |
| 9 | Pending refunds were not reserved against the balance; two refunds could race | Reservation under a row lock; pending and reserved amounts count | H11, H14, F08 |
| 10 | Refund denials left no trace | Non-founder attempts are refused, logged as refund_denied, and the database function refuses too | H07, Deno |
| 11 | A payment Razorpay reported as failed was shown as pending forever; lookup errors were all treated alike | Failed means failed; 4xx not found means rejected; 5xx or timeout means pending | H24 |
| 12 | Razorpay's order reply was trusted without checking | Id format, amount and currency must match or the order is failed | H25 |
| 13 | Secrets were not validated; a missing or reused secret ran silently | Fail closed with a generic message; the reason is logged server side only | H20, Deno |
| 14 | No request size limits or timeouts | 16 KB (API) and 256 KB (webhook) limits; 8 s and 4 s timeouts on Razorpay and database calls | H22, Deno 413 checks. Timeout behaviour under a hung connection: NOT TESTED |
| 15 | Unlimited order creation per client | 20 orders per business per hour (429) | H23 |
| 16 | CORS was always open to every origin | Optional ALLOWED_ORIGIN secret restricts it | NOT TESTED (default * verified only) |
| 17 | Auth service outage would look like a bad login | Mapped to 503 retryable | NOT TESTED (code path only) |
| 18 | **Bug I introduced while hardening and caught by tests:** replaying a completed full refund returned 'payment not found' | Reservation lookup now works for any payment state | H08, H09 |

## Your requested test areas

| Area | Status | Tests |
|---|---|---|
| Duplicate payment | PASS | H01, H02, V07, V09 |
| Forged signature (browser and webhook) | PASS | H03, H04, V01, V02, W01, Deno |
| Duplicate webhook | PASS | H05, H06, W04, W05, W06, Deno |
| Unauthorized refund | PASS | H07, F01, S05, Deno |
| Refund timeout and retry | PASS | H08, H09, H10, H12, H18, U21 |
| Invalid amount | PASS | H15, H16, H25, W07, V04 |
| Database connection failure | PASS | H17, H18, H19, U22, Deno (real outage with services stopped) |
| Real Razorpay Test Mode | NOT TESTED | No credentials |
| Deployment on your Supabase project | NOT TESTED | No access |
| Real phone, other browsers | NOT TESTED | Emulated Chromium only |

## Regression (all earlier tests re-run on the final code)

- Phase 1: 118 + 49 + 30 browser tests PASS, 30 export content checks PASS, 32 database tests PASS (fresh database with migrations 002, 003, 004).
- Phase 2 browser tests: 22 PASS (20 earlier plus 2 new).
- Fresh install of schema plus 002, 003, 004, and re-applying 003, 004, 002, 004 a second time: no errors.
- On a clean install no browser role can call any of the 18 payment functions; the server role can call all 18.
- Existing tests were adjusted only where behaviour became stricter on purpose: test secrets now look like real ones, a founder or deactivated account now gets 403 (was 400), a database failure now gets 503 (was 500), captured test events now carry a currency.
- Whether the newest functions work against a database that still has only the older 003 migration, or the older functions against 004: NOT TESTED.


### Payment logic against a real PostgreSQL 16 database (78)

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
| F09 | PASS | Refund call carries X-Refund-Idempotency taken from the request id: a repeat sends nothing, a new request gets a new key |  |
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
| H01 | PASS | Duplicate payment: two different captured payments on one order verified at the same time give one extension; the extra payment is flagged for refund |  |
| H02 | PASS | Duplicate payment: a payment of order A replayed against order B is rejected (order mismatch) and B stays unpaid |  |
| H03 | PASS | Forged signatures (wrong key, truncated, extended, empty, non-hex, wrong types, SQL text) are all rejected; nothing activated |  |
| H04 | PASS | Forged webhook (signed with the API secret, truncated, extended, or body changed after signing) is rejected; nothing stored or applied |  |
| H05 | PASS | Duplicate webhook: the same event delivered 6 times at once is applied exactly once; a later redelivery is a duplicate |  |
| H06 | PASS | Webhook already in progress elsewhere answers 409 (Razorpay retries) and applies nothing; after the claim goes stale it processes |  |
| H07 | PASS | Unauthorized refund: client, other client, unknown user refused (403); malformed user id refused (400); Razorpay never called; denials logged; database function also refuses |  |
| H08 | PASS | Refund timeout then retry: first reply "unknown" with the amount reserved; the retry completes with exactly one refund at Razorpay; later repeats are replays |  |
| H09 | PASS | Refund that Razorpay created but whose reply was lost: the webhook completes it; a retry is a replay and creates no second refund |  |
| H10 | PASS | Lost reply then immediate retry before any webhook: same idempotency key, Razorpay deduplicates, one refund |  |
| H11 | PASS | Concurrent refunds: two different requests that together exceed the payment, only one accepted |  |
| H12 | PASS | Double click: 3 simultaneous identical refund requests give one refund at Razorpay, one database row, period removed once |  |
| H13 | PASS | Razorpay rejects a refund: reservation released, no Razorpay text in the error, the failed request id is not reusable, a new request works |  |
| H14 | PASS | Refund events: refund.failed frees the balance; processed arriving before created is not downgraded; a dashboard-made refund is recorded |  |
| H15 | PASS | Invalid refund amounts (0, negative, fractional, string, NaN, Infinity, huge, objects, boolean, over balance) and bad request ids are rejected before anything is reserved or sent |  |
| H16 | PASS | Order and verify input validation: bad plan or user id, string/null/zero/huge months, path-injection payment ids are rejected without calling Razorpay |  |
| H17 | PASS | Database connection failure: every handler answers 503 retryable with a generic message (no connection details); a webhook is applied once the database is back |  |
| H18 | PASS | Database fails after Razorpay accepted a refund: 503, reservation kept, retry with the same request finishes with one refund |  |
| H19 | PASS | Database fails while applying a verified payment: 503; the webhook then activates exactly once even if the browser verifies again |  |
| H20 | PASS | Environment validation: missing, malformed, short, reused or spaced secrets make handlers fail closed (500 not configured) with no Razorpay or database call and no setting named |  |
| H21 | PASS | Secret-safe errors: database errors (constraint text, auth failures, stack traces, even embedded secrets) never reach callers but are logged for the operator |  |
| H22 | PASS | Webhook validation: unknown events ignored without storage; oversized, non-JSON and event-less signed bodies refused; malformed, zero, USD or bad-id payments recorded as invalid (200, no retry storm) and never applied; PII not stored; id-less events still dedupe |  |
| H23 | PASS | Order rate limit: the 21st order within an hour is refused (429) with a friendly message; other clients unaffected |  |
| H24 | PASS | Verification needs a captured, matching, INR payment: authorized pending, failed rejected, USD rejected, unknown rejected, Razorpay 5xx pending, founder and other client refused |  |
| H25 | PASS | Razorpay answers an order with a different amount: order marked failed, 502, no checkout details returned |  |

### Browser screens (22)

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
| U21 | PASS | Founder refund when Razorpay's reply is lost: the screen asks to retry safely, the retry completes, exactly one refund is created |  |
| U22 | PASS | Database outage while paying: friendly retryable message, no technical details shown, button usable again, nothing activated |  |
| U17 | PASS | Mobile: renew controls fit the screen, no sideways page scroll |  |
| U18 | PASS | Mobile: a payment works by tap end to end (+30 days) |  |
| U19 | PASS | No JavaScript errors on client, founder and mobile pages |  |
| U20 | PASS | Expired beyond grace: data locked, Subscription still opens and shows Expired, verified payment restores access |  |

### Real Deno runtime with real supabase-js (41)

| ID | Status | Test | Detail |
|---|---|---|---|
| DN01 | PASS | API preflight 200 |  |
| DN02 | PASS | API GET rejected 405 |  |
| DN03 | PASS | API no token 401 |  |
| DN04 | PASS | API forged token 401 |  |
| DN05 | PASS | API invalid JSON 400 |  |
| DN06 | PASS | API oversized body 413 |  |
| DN07 | PASS | API JSON array body 400 |  |
| DN08 | PASS | API unknown action 400 |  |
| DN09 | PASS | API forged signature: verified false (400) |  |
| DN10 | PASS | API client refund blocked 403 |  |
| DN11 | PASS | API denial written to audit log |  |
| DN12 | PASS | API founder refund of unknown payment 404 |  |
| DN13 | PASS | API founder invalid amount 400 |  |
| DN14 | PASS | API create-order, Razorpay unreachable: 502, order failed |  |
| DN15 | PASS | API that order row is failed in the database |  |
| DN16 | PASS | API bad plan id 400 |  |
| DN17 | PASS | API database down: 503 retryable |  |
| DN18 | PASS | API database down: generic message, no technical detail |  |
| DN19 | PASS | API database down: Retry-After header present |  |
| DN20 | PASS | Webhook GET 405 |  |
| DN21 | PASS | Webhook no signature 401 |  |
| DN22 | PASS | Webhook wrong signature 401 |  |
| DN23 | PASS | Webhook signed with API secret instead 401 |  |
| DN24 | PASS | Webhook 300KB body 413 |  |
| DN25 | PASS | Webhook with database unreachable: 503 retryable |  |
| DN26 | PASS | Webhook outage reply has no technical detail |  |
| DN27 | PASS | Webhook outage changed nothing |  |
| DN28 | PASS | Webhook retry after recovery: applied |  |
| DN29 | PASS | Subscription extended once (+90) |  |
| DN30 | PASS | Webhook replay: duplicate |  |
| DN31 | PASS | Webhook same payment under a new event id: still +90 |  |
| DN32 | PASS | Subscription still +90 |  |
| DN33 | PASS | Stored event holds no personal data |  |
| DN34 | PASS | Webhook unknown event ignored 200 |  |
| DN35 | PASS | Weak webhook secret: refuses with 500 |  |
| DN36 | PASS | Misconfiguration reply names no setting |  |
| DN37 | PASS | Short API secret: refuses with 500 |  |
| DN38 | PASS | API misconfiguration reply names no setting |  |
| DN39 | PASS | redact() removes every configured secret from text |  |
| DN40 | PASS | No secret or service key appears in any function log |  |
| DN41 | PASS | Function logs do record the operator-side cause |  |
