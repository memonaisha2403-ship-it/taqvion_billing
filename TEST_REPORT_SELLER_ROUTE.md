# TAQVION Seller Payments (Razorpay Route): Test Report

Statuses: **PASS** = executed and matched an expected result. **FAIL** = executed and did not match. **BLOCKED** = could not be run here (missing credentials, accounts or environment); no claim is made.

## Verdict

**Executed here: 116 new tests pass, 0 fail; 400 regression checks of earlier phases pass.** All of it ran against a local PostgreSQL 16 database, the real application code in a real browser, the real Deno runtime, and a SIMULATED Razorpay.

**This feature is NOT production ready.** Razorpay has not approved Route for your platform, and no test has touched the real Razorpay service, your Supabase project, or production. Complete the staging checks in SELLER_ROUTE_SETUP.md step 9 first.

## Your preservation rules

| Rule | Result | Evidence |
|---|---|---|
| Do not rebuild the project | PASS | Additive files only; same structure, branding and design |
| Do not delete, rename, truncate or modify existing tables or data | PASS | Schema snapshot (columns, constraints, indexes, policies, functions, triggers, views) is identical before and after 005; seller tests did not change any existing invoice, ERP payment, subscription payment or order (EX01) |
| Do not modify Founder/Client auth, panels, subscription logic, billing, Phase 2 functions or refunds | PASS | 11 existing files byte-identical (schema.sql, migrations 002 to 004, test_phase1.sql, core.ts, runtime.ts, razorpay-api, razorpay-webhook, manifest, sw). index.html: exactly 1 existing line changed (the menu definition, to add two menu items); everything else is new code. Phase 1 and Phase 2 suites pass unchanged |
| Inspect existing migrations, functions, RLS and payment flows first | PASS | Done before coding; the design reuses the existing tenant key (business_id, exposed as client_id in new tables) and ERP payments trigger |
| Only additive, backward-compatible migrations; never run on production | PASS | One new migration 005 plus a tested rollback. Applied only to local test databases. Existing SQL files were not re-run against anything except fresh local databases |
| Do not run existing production SQL again or change existing SQL files | PASS | No existing SQL file was changed (hash check); nothing was run on production |

## Your requirements

| Requirement | Status | Tests |
|---|---|---|
| Seller owns a Razorpay linked account, onboarding via Razorpay API | PASS (simulated) | OB01 to OB08, SU04, SU05, Deno onboarding |
| Two or more sellers, cross-tenant denial | PASS | PF05, PF06, SC01, SC02, SU13, SU14, SU18, SU21, Deno |
| Amount from the ERP invoice, never from the browser; account never from the browser | PASS | OR01 to OR03, OB01 (extra fields ignored), PF06, PF07 |
| Order, captured and signature verification, 100% transfer to the correct linked account | PASS (simulated) | PF01, PF02, PF06, PF07, SU09, SU14 |
| Failed, pending, duplicate and delayed webhooks | PASS | PF08 to PF13, SC05, SU08, Deno |
| Wrong amount and wrong seller | PASS | PF04, PF05, PF06, PF07, TR04 |
| Refunds: ownership, balance, idempotency, transfer reversal, no promise on settled funds | PASS (simulated) | RF01 to RF07, SU11, SU12 |
| Retry after timeout (onboarding, transfer, refund) | PASS | OB04, TR01, RF03, SU12 |
| Transfer failures | PASS | TR02, TR03, TR04, TR05, PF07 |
| Settlement reconciliation | PASS (simulated) | SE01, SE02, SE03, SU10 |
| Secrets and sensitive data | PASS | OB01, SC04, SC07, SC08, SU04, Deno log scan (no PAN, bank account, API secret, webhook secret or service key in any log, table or response) |
| Rate limiting and audit logs | PASS | OB05 (onboarding 5 per hour), OR07 (30 orders per hour), SC08, Deno |
| Client Panel settings and Founder monitoring without sensitive data | PASS | SU01 to SU21 |
| Existing Founder login, Client login, subscriptions, billing and Phase 2 payments still work | PASS | SU19, SU20, EX01 and the full earlier suites re-run |
| Real Razorpay Route, real onboarding, real transfers, refunds, settlements | BLOCKED | No Razorpay Test Mode credentials and no Route approval |
| Real webhook delivery from Razorpay | BLOCKED | Requires deployed functions and Razorpay |
| Deployment and migration on your Supabase project | BLOCKED | No access; use tests/verify_supabase_seller.sql |
| Real phone, Firefox, Safari | BLOCKED | Emulated Chromium only |

## Bugs found by the tests and fixed

- Razorpay's "needs clarification" text can echo a bank account number; it was being shown. Now sanitized and covered by ST01.
- ERP payment amount was stored as 118.0000000000000000 instead of 118.00. Now rounded (PF01).
- A customer who closed the payment window could not retry the same invoice for 30 minutes. A retry now reopens the same order when nothing changed, or replaces it if the balance changed (OR05, SU08).
- Several mistakes in my own test fixtures (cleanup order, test grants, an over-broad text check) were fixed in the tests only.

## Risks and limits you must know

- **Fees:** with 100% of each payment transferred, confirm with Razorpay who bears gateway and Route fees and taxes. If your platform account bears them, 0% commission means TAQVION pays them.
- **Refunds after settlement:** the refund asks Razorpay to reverse the transfer from the seller's linked account. If the funds were already settled, Razorpay rejects it, the refund is NOT processed, and the seller is told so. The platform never refunds from its own balance automatically.
- **Invoices after a refund:** the ERP invoice and payment rows are not changed by a refund (billing logic is untouched). Issue a credit note for the accounting entry.
- **Customer payment links are not built.** Payments are collected by the logged-in shopkeeper through checkout.
- **Strict activation:** payments need account status Active. Razorpay's documentation says transfers can start earlier, but this build is deliberately stricter.
- **Minimum online payment is Rs 1.00** (Razorpay's minimum transfer). UPI settlement accounts work in live mode only.
- Rate limits are database counters per seller, not network-level protection.
- Request timeouts exist (8, 10 and 4 seconds) but behaviour against a connection that hangs forever was not tested.

## Unverified against live Razorpay

I read Razorpay's public documentation during this work (composite linked-account onboarding with an Idempotency-Key, payment transfers with a minimum of Rs 1, refunds with reverse_all, transfer reversals, and the transfer, settlement and product.route webhook events). The simulation follows those pages, but these details were not confirmed against real responses and must be checked in staging: the list of accepted business_type values; the exact response shape when creating transfers (collection or single object, both handled); requirement structures in needs_clarification; the exact fields carried by transfer and settlement events; whether the account.suspended and account.rejected events exist (handled if sent; the Refresh button also catches suspensions); and the X-Refund-Idempotency header behaviour.


### Seller payment logic against a real PostgreSQL database with simulated Razorpay Route (55)

| ID | Status | Test | Detail |
|---|---|---|---|
| OB01 | PASS | Onboarding: valid details create a Route linked account with idempotency key and unique reference; payments stay off; account and PAN never stored or logged |  |
| OB02 | PASS | Payments cannot be enabled, and orders cannot be created, before Razorpay activates the account |  |
| OB03 | PASS | Onboarding validation rejects bad PAN, IFSC, account number, UPI id, GSTIN, type, missing terms and missing PAN for registered businesses; sends nothing to Razorpay |  |
| OB04 | PASS | Onboarding timeout then retry: same idempotency key, Razorpay deduplicates, exactly one linked account |  |
| OB05 | PASS | Razorpay rejection: friendly sanitized message (no long digit runs echoed), attempt failed, a corrected retry works; 6th attempt within an hour is rate limited |  |
| OB06 | PASS | Razorpay 409 and 401 give generic messages without PAN, keys or platform details; transient 500 and timeout are retryable (202) |  |
| OB07 | PASS | A seller that is already connected cannot onboard again; another seller is unaffected |  |
| OB08 | PASS | Founder and unknown users cannot onboard (client role required); malformed user id refused |  |
| ST01 | PASS | Status refresh follows Razorpay: under review, needs clarification (sanitized requirements, no digits echoed), then activated; payments stay OFF until the seller enables |  |
| ST02 | PASS | Status refresh is throttled to once per 15 seconds per seller |  |
| ST03 | PASS | Account webhooks: product.route.activated applies; replay is a duplicate; an older event is ignored; unknown accounts ignored; leaving activated switches payments off |  |
| OR01 | PASS | Order amount comes from the ERP invoice balance (Rs 118.00 = 11800 paise), sent to Razorpay as INR with auto capture; a browser-sent amount or account is ignored |  |
| OR02 | PASS | A partly paid invoice is charged only its remaining balance (118 - 50 = Rs 68.00) |  |
| OR03 | PASS | Orders are refused for another seller's invoice, a non-sale document, a fully paid invoice, and a balance under Rs 1 |  |
| OR04 | PASS | Orders are refused when payments are switched off or the account is not activated; founder cannot create orders |  |
| OR05 | PASS | Retry after a closed payment window reopens the SAME open order (no second Razorpay order); a changed invoice balance replaces it; the same idempotency key replays; a stale open order (30 min) is replaced |  |
| OR06 | PASS | Razorpay down or answering a different amount: order marked failed, 502, no checkout details; a retry creates a fresh order |  |
| OR07 | PASS | Order rate limit: the 31st order in an hour is refused (429) |  |
| PF01 | PASS | Successful payment: signature and captured status verified, ERP payment recorded (invoice paid), 100% (11800 paise) transferred to the seller's OWN linked account |  |
| PF02 | PASS | Verifying the same payment 5 more times creates no second ERP payment and no second transfer |  |
| PF03 | PASS | Forged signatures (wrong key, truncated, empty, wrong types, SQL text) are rejected and record nothing |  |
| PF04 | PASS | Wrong amount: Razorpay amount differs from the order (verify) or from the invoice (webhook): nothing recorded or transferred, mismatch audited |  |
| PF05 | PASS | Wrong seller: seller B cannot verify, refund or retry seller A's order or transaction; B cannot create an order for A's invoice |  |
| PF06 | PASS | Three sellers paying at the same time: every transfer goes to its own seller with its own amount, none crosses over |  |
| PF07 | PASS | Defence in depth: if a seller's stored Razorpay account id changes after the order, the transfer is BLOCKED (no money moves) and audited |  |
| PF08 | PASS | Failed payment: Razorpay says failed (400, nothing recorded); payment.failed webhook marks the order failed; a later successful payment on the same order is still recorded |  |
| PF09 | PASS | Authorized-but-not-captured payments are pending (202) and never recorded; Razorpay lookup errors: 4xx rejected, 5xx pending |  |
| PF10 | PASS | Delayed webhook: if the browser never returns, payment.captured records and transfers; a later browser verify is a duplicate |  |
| PF11 | PASS | Duplicate webhook: the same event delivered 6 times at once records and transfers exactly once; redelivery is a duplicate; a second event id for the same payment changes nothing |  |
| PF12 | PASS | Webhooks for orders that are not seller orders (e.g. subscription payments) are ignored with 200; order.paid works like payment.captured; invalid or foreign-currency payloads are audited, not applied |  |
| PF13 | PASS | A second payment on an already paid order is flagged for refund and gets no second transfer |  |
| TR01 | PASS | Transfer reply lost: status pending; retry adopts the transfer Razorpay already created; exactly one transfer exists |  |
| TR02 | PASS | Transfer rejected by Razorpay (e.g. platform balance): payment stays recorded, transfer marked failed with a sanitized reason, a later retry succeeds, attempts are counted |  |
| TR03 | PASS | Transfer attempts are capped at 8; concurrent retries do not double-send (busy) |  |
| TR04 | PASS | Transfer webhooks: processed then failed is not downgraded; failed is recorded; reversed amount and settlement fields update; a foreign recipient is flagged and ignored |  |
| TR05 | PASS | A failed transfer event on a fresh transfer is recorded with a sanitized description |  |
| SE01 | PASS | Settlement reconciliation: settlement.processed fetches that settlement's transfers and marks them settled; status refresh also reconciles settled transfers; replay is idempotent |  |
| SE02 | PASS | Status refresh reconciles a transfer that Razorpay reports as processed and settled even if no webhook arrived |  |
| SE03 | PASS | Settlement lookup failing returns 503 so Razorpay retries; the retry then reconciles |  |
| RF01 | PASS | Seller refund: partial and full succeed with reverse_all, balance enforced (over-refund refused), refunded totals and transfer reversal tracked, invoice and Founder subscription data untouched |  |
| RF02 | PASS | Refund idempotency: 3 simultaneous identical requests, and a repeat after completion, create exactly one refund |  |
| RF03 | PASS | Refund timeout then retry (reply lost after Razorpay created it): one refund, reservation held meanwhile, same idempotency key |  |
| RF04 | PASS | Funds already settled: Razorpay cannot reverse the transfer, so the refund is NOT processed, nothing is promised, the reservation is released and the failed request id cannot be reused |  |
| RF05 | PASS | If the transfer never succeeded (failed), the refund is made without reversing a transfer |  |
| RF06 | PASS | Refund input validation and ownership: bad amounts, bad request ids, other seller, founder, unpaid transaction are all refused before Razorpay is called |  |
| RF07 | PASS | Refund webhooks: pending then processed completes it; processed before created is not downgraded; refund.failed frees the balance; a refund made in the Razorpay dashboard is recorded |  |
| SC01 | PASS | Row Level Security: each seller reads only its own rows (accounts, transactions, transfers, refunds, onboarding, audit); founder and anonymous cannot read base tables; no browser role can write |  |
| SC02 | PASS | Founder monitoring view shows status and counts only: no Razorpay ids, bank hints, emails, amounts or PAN; non-founders see nothing |  |
| SC03 | PASS | No browser role can call any server function; service role can |  |
| SC04 | PASS | Environment validation fails closed with a generic message and no Razorpay or database call: missing, short, malformed or reused secrets (including the seller webhook secret) |  |
| SC05 | PASS | Webhook hardening: forged, truncated, wrong-secret (subscription webhook secret) and tampered bodies rejected; unknown events ignored; oversized and non-JSON refused |  |
| SC06 | PASS | Database connection failure: every handler answers 503 retryable with a generic message; a webhook is applied once the database is back |  |
| SC07 | PASS | Secret-safe errors: database errors (constraint text, auth failures, stack traces, embedded secrets) never reach callers; webhook failure mid-way releases the event so the retry succeeds |  |
| SC08 | PASS | Audit trail and secret hygiene: onboarding, payment and refund are all audited; no PAN, bank account, API secret or webhook secret appears in any seller table, audit log, operator log or response during a full onboarding, payment and refund cycle |  |
| EX01 | PASS | Existing data and features untouched: no existing invoice, ERP payment, subscription payment or Phase 2 order changed by any seller-payment test; existing tables keep their definitions; all 3 sellers' ERP payments appear only on their own invoices |  |

### Browser tests of the Client and Founder screens (23)

| ID | Status | Test | Detail |
|---|---|---|---|
| SU01 | PASS | Mobile: Razorpay settings with the connect form fit a 390px phone (no sideways page scroll, every control inside the screen) |  |
| SU01b | PASS | Mobile: no JavaScript errors |  |
| SU02 | PASS | Menus: client sees Razorpay payments with all existing items intact; founder item absent |  |
| SU03 | PASS | The page states 0% TAQVION commission, Razorpay fees and taxes, non-instant settlement, and approval requirement |  |
| SU04 | PASS | Connect: bad PAN is refused with a message and nothing reaches Razorpay; valid details connect, sensitive fields are cleared, nothing sensitive stored |  |
| SU05 | PASS | Before activation: payments are off, status says waiting for Razorpay, no collect table, and no enable button |  |
| SU06 | PASS | Refresh status after Razorpay activates the account: shows Active; the seller then switches payments on |  |
| SU07 | PASS | Collect table lists only this seller's unpaid invoices with their balances |  |
| SU08 | PASS | Failed card, closed window, forged signature and not-yet-captured payments: honest messages, nothing recorded, retries reuse the same Razorpay order |  |
| SU09 | PASS | Successful payment: verified on the server, ERP payment and invoice updated, 100% transferred to THIS seller's linked account, history shows paid and transfer status |  |
| SU10 | PASS | Settlement status: a webhook marks the transfer settled and the history shows it |  |
| SU11 | PASS | Seller refund from the screen (blank = full): processed with reversal, history shows refunded; invoice and subscription data untouched |  |
| SU12 | PASS | Refund whose Razorpay reply is lost: screen says to retry safely, the retry completes, exactly one refund exists |  |
| SU13 | PASS | Seller B (separately connected) sees only its own account, invoices and transactions, never seller A's |  |
| SU14 | PASS | Seller B's payment goes to B's linked account only (not A's), with B's amount |  |
| SU15 | PASS | Database outage while collecting: friendly retry message, no technical details, nothing recorded |  |
| SU16 | PASS | Founder menu keeps Dashboard, Clients, Plans, Audit, Payments & revenue and adds Seller payments |  |
| SU17 | PASS | Founder monitoring shows each seller's connection status and counts only, with no bank, PAN, email, Razorpay account ids or amounts |  |
| SU18 | PASS | Founder cannot read seller tables directly from the browser (RLS), only the safe view |  |
| SU19 | PASS | Existing founder pages still work: Dashboard (original cards), Clients, Plans, Audit, Payments and revenue (Phase 2) |  |
| SU20 | PASS | Existing client pages still work for seller A: Dashboard, Invoices, Reports, Products, Customers, Subscription with the Phase 2 renew section |  |
| SU21 | PASS | Seller B can read only its own account row through the data API |  |
| SU22 | PASS | No JavaScript errors on seller, founder and mobile pages |  |

### Real Deno runtime for the new functions (38)

| ID | Status | Test | Detail |
|---|---|---|---|
| SD01 | PASS | Webhook GET 405 |  |
| SD02 | PASS | Webhook no signature 401 |  |
| SD03 | PASS | Webhook signed with the SUBSCRIPTION webhook secret: 401 |  |
| SD04 | PASS | Webhook signed with the API secret: 401 |  |
| SD05 | PASS | Webhook 300KB body 413 |  |
| SD06 | PASS | Webhook unknown event ignored 200 |  |
| SD07 | PASS | Webhook product.route.activated applied |  |
| SD08 | PASS | Seller account became activated in the database |  |
| SD09 | PASS | Webhook replay is a duplicate |  |
| SD10 | PASS | Older out-of-order event ignored (account stays activated) |  |
| SD11 | PASS | Account still activated |  |
| SD12 | PASS | Webhook with database down: 503 retryable |  |
| SD13 | PASS | Outage reply has no technical detail |  |
| SD14 | PASS | Retry after recovery applies the suspension |  |
| SD15 | PASS | Suspension switched payments off |  |
| SD16 | PASS | Weak webhook secret: fails closed 500 |  |
| SD17 | PASS | Misconfiguration reply names no setting |  |
| SD18 | PASS | Account: GET 405 |  |
| SD19 | PASS | Account: no token 401 |  |
| SD20 | PASS | Account: forged token 401 |  |
| SD21 | PASS | Account: oversized body 413 |  |
| SD22 | PASS | Account: invalid JSON 400 |  |
| SD23 | PASS | Account: seller A sees its own state |  |
| SD24 | PASS | Account: seller B (not connected) sees not_connected, never A's state |  |
| SD25 | PASS | Account: founder is refused (no client business) 403 |  |
| SD26 | PASS | Account: non-boolean enabled value rejected 400 |  |
| SD27 | PASS | Account: database down gives 503 |  |
| SD28 | PASS | Account: outage reply is generic |  |
| SD29 | PASS | Order: another seller's / unknown invoice 404 |  |
| SD30 | PASS | Order: malformed invoice id 400 |  |
| SD31 | PASS | Order: seller not connected is refused 409 |  |
| SD32 | PASS | Refund: unknown transaction 404 (ownership enforced) |  |
| SD33 | PASS | Refund: invalid amount 400 |  |
| SD34 | PASS | Onboard: Razorpay unreachable gives retryable 202 and keeps the attempt |  |
| SD35 | PASS | Onboard: attempt stored as submitted |  |
| SD36 | PASS | Onboard: invalid PAN rejected 400 |  |
| SD37 | PASS | Onboard: PAN and bank account never stored in the database |  |
| SD38 | PASS | No PAN, bank account, API secret, webhook secret or service key in any function log |  |

### Preservation and migration checks (executed)

| Check | Status |
|---|---|
| 11 existing files byte-identical to before | PASS |
| Schema snapshot identical before and after 005 | PASS |
| 005 runs twice without error | PASS |
| Rollback restores the exact pre-005 schema (0 seller tables, 0 sp_ functions, 0 view) | PASS |
| Re-applying 005 after a rollback works | PASS |
| Fresh install of schema plus 002, 003, 004, 005 | PASS |
| tests/verify_supabase_seller.sql returns true on all 10 rows on a clean local install (it correctly shows false if someone blanket-grants function permissions, which the Phase 1 local test script does) | PASS |
| deno check of all 11 functions | PASS |

### Earlier suites re-run on the final code

Phase 1: 118 + 49 + 30 browser tests, 30 export content checks, 32 database tests. Phase 2 and hardening: 78 core tests, 22 browser tests, 41 Deno checks. All PASS.

