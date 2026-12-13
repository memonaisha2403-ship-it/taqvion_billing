# TAQVION BILLING & INVENTORY SOFTWARE: project package

MADE BY TAQVION | One Smart Business Solution.

## What is inside
- `index.html`, `manifest.json`, `sw.js`, `logo.jpeg`: the app (Founder panel and Client panel).
- `schema.sql`: base database. Then run `migrations/002_reports.sql`, `003_razorpay.sql`, `004_razorpay_hardening.sql` in that order.
- `supabase/`: Razorpay server functions (`razorpay-api`, `razorpay-webhook`, shared code) and `config.toml`.
- `SETUP_PHASE2.md`: deployment steps for payments. Phase 1 reports need no extra setup.
- `TEST_REPORT.md` (Phase 1), `TEST_REPORT_PHASE2.md` and `TEST_REPORT_PHASE2_HARDENING.md` (Phase 2): what passed and what was NOT tested.
- `tests/`: SQL tests, `verify_supabase.sql` and `verify_supabase_p2.sql` (run these on your own Supabase project), test harnesses and screenshots.

## Order to deploy
1. Supabase: run schema.sql, then the three migrations, then both verify scripts (every row must be true).
2. Set `CONFIG.URL` and `CONFIG.ANON` in `index.html` (anon public key only, never the service role key).
3. Follow SETUP_PHASE2.md for Razorpay secrets and functions (use Test Mode first).
4. Deploy the folder to Vercel as a static site.

## Not yet tested
Real Supabase project, real Razorpay Test Mode, real phones. Phases 3 and 4 are not built.

## Seller payments (Razorpay Route), added later
- `migrations/005_seller_route.sql` (additive) and `migrations/rollback/005_seller_route_rollback.sql`.
- `supabase/functions/seller-razorpay-*` (7 functions) and `_shared/seller_core.ts`, `_shared/seller_runtime.ts`.
- Read `SELLER_ROUTE_SETUP.md` (deployment), `SELLER_ROUTE_ROLLBACK.md`, `TEST_REPORT_SELLER_ROUTE.md`. Not production ready until Razorpay approves Route and staging tests pass.
- `tests/verify_supabase_seller.sql` runs on your own Supabase project.
- Never run `tests/test_phase1.sql` on a real project: it is a local test script that blanket-grants function permissions. Only run the `verify_supabase*.sql` scripts there.

## Founder Client Add fix
- New `supabase/functions/admin-create-client/` function and updated Founder Clients UI provide automatic Auth invitation before calling the existing `admin_create_client` RPC.
- Follow `CLIENT_CREATION_FIX.md` to deploy and test it.
