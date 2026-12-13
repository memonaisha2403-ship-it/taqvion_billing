# TAQVION Phase 1 (Reporting): Final Verification Report

Statuses: **PASS** = executed and matched an independently calculated expectation. **FAIL** = executed and did not match. **NOT TESTED** = could not be executed here; no claim is made.

## Verdict

Phase 1 passes **259** automated checks with **0 failures** in a stand-in environment. It is **not fully verified** until you run `tests/verify_supabase.sql` on your real Supabase project (item 1) and try one report on a real phone (item 10). Phase 2 has NOT been started.

## Your 10 requirements

| # | Requirement | Status | How it was tested |
|---|---|---|---|
| 1 | Migration on the actual Supabase project | NOT TESTED | I have no access to your project. The same migration ran cleanly on PostgreSQL 16 (PASS below). Run `tests/verify_supabase.sql` on your project and every row must be true. |
| 2 | Every Reports screen | PASS | All 10 reports rendered in a real Chromium browser against the real app code and a real database (S01 to S10), plus matrix tests. |
| 3 | PDF export | PASS | 10 reports downloaded and the PDF text read back: title, business, period, footer, first and last row, totals (XV-*-pdf). |
| 4 | Excel export | PASS | 10 files opened with openpyxl: sheet, header, row count and every value equal to database rows (XV-*-xlsx). |
| 5 | CSV export | PASS | 10 files parsed: header, row count and every value equal (XV-*-csv). |
| 6 | All date filters | PASS | Today, yesterday, week, month, previous month, year, custom on 6 date-based reports, each UI total compared with an independent SQL query, and the displayed range checked (DF*). |
| 7 | Customer, supplier and product filters | PASS | Each party and product on the relevant reports, including empty results (FP*, FI*, F00). |
| 8 | Expenses and profit | PASS | Add, validate, delete in the UI; profit falls by exactly the expense; old expenses excluded; profit not sales minus purchases (E01 to E07, EP*, V06). |
| 9 | RLS isolation between clients | PASS | Two clients, direct database API calls with each client's token: reads, report(), inserts, updates, deletes and create_invoice across tenants all blocked (R01 to R12). Local PostgREST, not Supabase itself. |
| 10a | Desktop (1366x800) | PASS | Chromium desktop viewport. |
| 10b | Mobile (390x844, touch) | PASS (emulated) | Emulated phone viewport with touch taps. NOT TESTED on a physical Android or iPhone. |
| 10c | Real CDN delivery of PDF/Excel/Supabase libraries | NOT TESTED | The sandbox cannot reach the CDNs. The identical pinned versions were served from npm copies. Your first export on the live site confirms this. |
| 10d | Firefox, Safari, real Android Chrome | NOT TESTED | Only Chromium was available. |

## Bugs found and fixed

| Bug | Found by | Fix |
|---|---|---|
| GST report exposed an internal sorting column called `o` as a visible column | Browser matrix test DF003 | `migrations/002_reports.sql` now returns only section, cgst, sgst, igst, total |
| GST report showed a meaningless combined Total row (output + input + net) in screen, PDF and Excel | Review plus test V04 | `index.html`: GST excluded from Total row |
| On phones the official logo was squashed into a thin distorted sliver in the top menu | Visual check of the mobile screenshot (no automated test can see this) | `index.html`: one CSS rule inside the existing mobile media query keeps the logo 44px square. Confirmed in a new screenshot |

Test-code mistakes I fixed (not app bugs): wrong URL rewrite, locator text calls, number formatting in two assertions, and sessions shared between test browsers. Two early download timeouts were caused by my test clicking exports back to back; with a short pause 6 of 6 downloads succeeded for each of the two reports affected (X-stress).

## Known behaviours to be aware of

- After the logo CSS fix I re-ran only the RLS, Founder and mobile tests (30 of 30 PASS). The desktop and export tests ran before that change; the CSS rule only applies below 760px width, so they are unaffected, but they were not re-run.
- On a phone the menu fills the whole first screen before the content. This is the existing design and I did not change it.
- Old invoices: cost per item is the product's cost at migration time, not true historical cost.
- Outstanding and stock reports show the position today, whatever dates are selected.
- Credit and debit notes reduce outstanding balances in total; they are not matched to a specific invoice.
- When a save is rejected by the database (for example a negative expense) the existing code shows the error alert and also raises an unhandled promise rejection in the browser console. The user sees a correct message and nothing is saved. I left the existing helper unchanged as instructed.

## Results

Browser and export tests: 227 PASS, 0 FAIL. Database tests: 32 PASS.

How to rerun: see `tests/harness/` (seed.sql, browser_tests.mjs, verify_exports.py) and `tests/test_phase1.sql`.

### Database tests (PostgreSQL 16, final migration)

| Result | Test |
|---|---|
| PASS | invoice status partial = 1 |
| PASS | invoice total 1062 (900 + 162 GST) = 1062.00 |
| PASS | stock = 100-10+2-1+50 = 141 |
| PASS | net revenue = 800.00 |
| PASS | COGS net of returns = 540 |
| PASS | gross profit = 260.00 |
| PASS | net profit (after expenses, purchases excluded) = 160.00 |
| PASS | memo purchases = 3000.00 |
| PASS | memo collections = 500 |
| PASS | GST output total = 144.00 |
| PASS | GST output IGST = 18.00 |
| PASS | GST input total = 540.00 |
| PASS | GST net payable = -396.00 |
| PASS | customer outstanding = 444.00 |
| PASS | supplier payable = 3540.00 |
| PASS | stock valuation = 8460.00 |
| PASS | product net qty = 9 |
| PASS | product profit = 260.00000000000000000000 |
| PASS | sales report rows (3 docs) = 3 |
| PASS | collections total = 500 |
| PASS | yesterday-only range empty = 0 |
| PASS | low stock empty = 0 |
| PASS | B sees 0 invoices = 0 |
| PASS | B sees 0 customers = 0 |
| PASS | B sales report empty = 0 |
| PASS | B pnl revenue 0 = 0 |
| PASS | cross-tenant insert blocked |
| PASS | B cannot use A product (Unknown product) |
| PASS | B cannot read A report via party filter = 0 |
| PASS | within 7-day grace: still active = 4 |
| PASS | after grace: data hidden = 0 |
| PASS | expired account blocked (Account inactive) |

### Browser, export, RLS and mobile tests

| ID | Status | Test | Detail |
|---|---|---|---|
| D001 | PASS | Desktop: client login shows Reports and Expenses in menu, Founder items absent |  |
| S01 | PASS | Reports screen "sales" renders (heading, table or empty message, no JS error) |  |
| S02 | PASS | Reports screen "purchases" renders (heading, table or empty message, no JS error) |  |
| S03 | PASS | Reports screen "gst" renders (heading, table or empty message, no JS error) |  |
| S04 | PASS | Reports screen "pnl" renders (heading, table or empty message, no JS error) |  |
| S05 | PASS | Reports screen "stock" renders (heading, table or empty message, no JS error) |  |
| S06 | PASS | Reports screen "lowstock" renders (heading, table or empty message, no JS error) |  |
| S07 | PASS | Reports screen "cust_out" renders (heading, table or empty message, no JS error) |  |
| S08 | PASS | Reports screen "sup_pay" renders (heading, table or empty message, no JS error) |  |
| S09 | PASS | Reports screen "collections" renders (heading, table or empty message, no JS error) |  |
| S10 | PASS | Reports screen "products" renders (heading, table or empty message, no JS error) |  |
| DF001 | PASS | sales/sales / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF002 | PASS | purchases/purchases / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF003 | PASS | gst/gst / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF004 | PASS | pnl/pnl_rev / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF005 | PASS | pnl/pnl_cogs / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF006 | PASS | pnl/pnl_exp / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF007 | PASS | pnl/pnl_net / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF008 | PASS | collections/collections / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF009 | PASS | products/products / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| DF010 | PASS | sales/sales / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF011 | PASS | purchases/purchases / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF012 | PASS | gst/gst / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF013 | PASS | pnl/pnl_rev / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF014 | PASS | pnl/pnl_cogs / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF015 | PASS | pnl/pnl_exp / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF016 | PASS | pnl/pnl_net / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF017 | PASS | collections/collections / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF018 | PASS | products/products / yesterday 2026-12-04..2026-12-04 / all / UI total equals independent DB query |  |
| DF019 | PASS | sales/sales / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF020 | PASS | purchases/purchases / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF021 | PASS | gst/gst / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF022 | PASS | pnl/pnl_rev / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF023 | PASS | pnl/pnl_cogs / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF024 | PASS | pnl/pnl_exp / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF025 | PASS | pnl/pnl_net / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF026 | PASS | collections/collections / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF027 | PASS | products/products / week 2026-11-30..2026-12-05 / all / UI total equals independent DB query |  |
| DF028 | PASS | sales/sales / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF029 | PASS | purchases/purchases / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF030 | PASS | gst/gst / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF031 | PASS | pnl/pnl_rev / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF032 | PASS | pnl/pnl_cogs / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF033 | PASS | pnl/pnl_exp / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF034 | PASS | pnl/pnl_net / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF035 | PASS | collections/collections / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF036 | PASS | products/products / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF037 | PASS | sales/sales / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF038 | PASS | purchases/purchases / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF039 | PASS | gst/gst / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF040 | PASS | pnl/pnl_rev / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF041 | PASS | pnl/pnl_cogs / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF042 | PASS | pnl/pnl_exp / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF043 | PASS | pnl/pnl_net / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF044 | PASS | collections/collections / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF045 | PASS | products/products / prev 2026-11-01..2026-11-30 / all / UI total equals independent DB query |  |
| DF046 | PASS | sales/sales / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF047 | PASS | purchases/purchases / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF048 | PASS | gst/gst / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF049 | PASS | pnl/pnl_rev / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF050 | PASS | pnl/pnl_cogs / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF051 | PASS | pnl/pnl_exp / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF052 | PASS | pnl/pnl_net / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF053 | PASS | collections/collections / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF054 | PASS | products/products / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| DF055 | PASS | sales/sales / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF056 | PASS | purchases/purchases / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF057 | PASS | gst/gst / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF058 | PASS | pnl/pnl_rev / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF059 | PASS | pnl/pnl_cogs / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF060 | PASS | pnl/pnl_exp / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF061 | PASS | pnl/pnl_net / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF062 | PASS | collections/collections / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| DF063 | PASS | products/products / custom 2026-11-25..2026-12-04 / all / UI total equals independent DB query |  |
| PS064 | PASS | stock/stock / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| PS065 | PASS | stock/stock / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| PS066 | PASS | lowstock/lowstock / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| PS067 | PASS | lowstock/lowstock / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| PS068 | PASS | cust_out/cust_out / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| PS069 | PASS | cust_out/cust_out / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| PS070 | PASS | sup_pay/sup_pay / today 2026-12-05..2026-12-05 / all / UI total equals independent DB query |  |
| PS071 | PASS | sup_pay/sup_pay / year 2026-01-01..2026-12-05 / all / UI total equals independent DB query |  |
| F00 | PASS | Party dropdown lists customers for sales and suppliers for purchases |  |
| FP072 | PASS | sales/sales / year 2026-01-01..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP073 | PASS | sales/sales / today 2026-12-05..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP074 | PASS | sales/sales / year 2026-01-01..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FP075 | PASS | sales/sales / today 2026-12-05..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FP076 | PASS | purchases/purchases / year 2026-01-01..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP077 | PASS | purchases/purchases / today 2026-12-05..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP078 | PASS | purchases/purchases / year 2026-01-01..2026-12-05 / Supplier Two / UI total equals independent DB query |  |
| FP079 | PASS | purchases/purchases / today 2026-12-05..2026-12-05 / Supplier Two / UI total equals independent DB query |  |
| FP080 | PASS | cust_out/cust_out / year 2026-01-01..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP081 | PASS | cust_out/cust_out / today 2026-12-05..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP082 | PASS | cust_out/cust_out / year 2026-01-01..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FP083 | PASS | cust_out/cust_out / today 2026-12-05..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FP084 | PASS | sup_pay/sup_pay / year 2026-01-01..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP085 | PASS | sup_pay/sup_pay / today 2026-12-05..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP086 | PASS | sup_pay/sup_pay / year 2026-01-01..2026-12-05 / Supplier Two / UI total equals independent DB query |  |
| FP087 | PASS | sup_pay/sup_pay / today 2026-12-05..2026-12-05 / Supplier Two / UI total equals independent DB query |  |
| FP088 | PASS | collections/collections / year 2026-01-01..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP089 | PASS | collections/collections / today 2026-12-05..2026-12-05 / Cust One / UI total equals independent DB query |  |
| FP090 | PASS | collections/collections / year 2026-01-01..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP091 | PASS | collections/collections / today 2026-12-05..2026-12-05 / Supplier One / UI total equals independent DB query |  |
| FP092 | PASS | collections/collections / year 2026-01-01..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FP093 | PASS | collections/collections / today 2026-12-05..2026-12-05 / Cust Two / UI total equals independent DB query |  |
| FI094 | PASS | products/products / year 2026-01-01..2026-12-05 / Widget / UI total equals independent DB query |  |
| FI095 | PASS | stock/stock / year 2026-01-01..2026-12-05 / Widget / UI total equals independent DB query |  |
| FI096 | PASS | lowstock/lowstock / year 2026-01-01..2026-12-05 / Widget / UI total equals independent DB query |  |
| FI097 | PASS | products/products / year 2026-01-01..2026-12-05 / Gizmo / UI total equals independent DB query |  |
| FI098 | PASS | stock/stock / year 2026-01-01..2026-12-05 / Gizmo / UI total equals independent DB query |  |
| FI099 | PASS | lowstock/lowstock / year 2026-01-01..2026-12-05 / Gizmo / UI total equals independent DB query |  |
| FI100 | PASS | sales/sales / custom 2026-11-25..2026-12-04 / Cust One / UI total equals independent DB query |  |
| V01 | PASS | Validation: From date after To date is rejected with a message |  |
| V02 | PASS | Validation: missing dates are rejected with a message |  |
| V03 | PASS | Empty result shows "No records match" and not a broken table |  |
| V04 | PASS | GST report has no misleading combined Total row |  |
| V05 | PASS | Quotations are excluded from every report |  |
| V06 | PASS | Report numbers use the stored (not edited) cost: GP line = revenue - COGS |  |
| E01 | PASS | Expenses list shows the 3 seeded expenses |  |
| E02 | PASS | Expense validation: empty category is rejected |  |
| E03 | PASS | Expense validation: negative amount rejected by database, nothing saved |  |
| E04 | PASS | Expense can be added from the UI (saved to DB with today date) |  |
| E05 | PASS | Profit falls by exactly the new expense (net profit before - after = 250) |  |
| EP001 | PASS | pnl/pnl_rev / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP002 | PASS | pnl/pnl_cogs / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP003 | PASS | pnl/pnl_exp / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP004 | PASS | pnl/pnl_net / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| E06 | PASS | Expense can be deleted from the UI |  |
| EP005 | PASS | pnl/pnl_rev / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP006 | PASS | pnl/pnl_cogs / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP007 | PASS | pnl/pnl_exp / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| EP008 | PASS | pnl/pnl_net / month 2026-12-01..2026-12-05 / all / UI total equals independent DB query |  |
| E07 | PASS | Only seeded expenses of other months/years excluded: Old expense (999, 400 days ago) not in year P&L |  |
| X-sales-pdf | PASS | PDF export downloads for "sales" with correct file name |  |
| X-sales-xlsx | PASS | Excel export downloads for "sales" with correct file name |  |
| X-sales-csv | PASS | CSV export downloads for "sales" with correct file name |  |
| X-purchases-pdf | PASS | PDF export downloads for "purchases" with correct file name |  |
| X-purchases-xlsx | PASS | Excel export downloads for "purchases" with correct file name |  |
| X-purchases-csv | PASS | CSV export downloads for "purchases" with correct file name |  |
| X-gst-pdf | PASS | PDF export downloads for "gst" with correct file name |  |
| X-gst-xlsx | PASS | Excel export downloads for "gst" with correct file name |  |
| X-gst-csv | PASS | CSV export downloads for "gst" with correct file name |  |
| X-pnl-pdf | PASS | PDF export downloads for "pnl" with correct file name |  |
| X-pnl-xlsx | PASS | Excel export downloads for "pnl" with correct file name |  |
| X-pnl-csv | PASS | CSV export downloads for "pnl" with correct file name |  |
| X-stock-pdf | PASS | PDF export downloads for "stock" with correct file name |  |
| X-stock-xlsx | PASS | Excel export downloads for "stock" with correct file name |  |
| X-stock-csv | PASS | CSV export downloads for "stock" with correct file name |  |
| X-lowstock-pdf | PASS | PDF export downloads for "lowstock" with correct file name |  |
| X-lowstock-xlsx | PASS | Excel export downloads for "lowstock" with correct file name |  |
| X-lowstock-csv | PASS | CSV export downloads for "lowstock" with correct file name |  |
| X-cust_out-pdf | PASS | PDF export downloads for "cust_out" with correct file name |  |
| X-cust_out-xlsx | PASS | Excel export downloads for "cust_out" with correct file name |  |
| X-cust_out-csv | PASS | CSV export downloads for "cust_out" with correct file name |  |
| X-sup_pay-pdf | PASS | PDF export downloads for "sup_pay" with correct file name |  |
| X-sup_pay-xlsx | PASS | Excel export downloads for "sup_pay" with correct file name |  |
| X-sup_pay-csv | PASS | CSV export downloads for "sup_pay" with correct file name |  |
| X-collections-pdf | PASS | PDF export downloads for "collections" with correct file name |  |
| X-collections-xlsx | PASS | Excel export downloads for "collections" with correct file name |  |
| X-collections-csv | PASS | CSV export downloads for "collections" with correct file name |  |
| X-products-pdf | PASS | PDF export downloads for "products" with correct file name |  |
| X-products-xlsx | PASS | Excel export downloads for "products" with correct file name |  |
| X-products-csv | PASS | CSV export downloads for "products" with correct file name |  |
| X-stress-pnl | PASS | Excel export of pnl succeeds 6 times in a row |  |
| X-stress-sup_pay | PASS | PDF export of sup_pay succeeds 6 times in a row |  |
| X-empty | PASS | Export on an empty report is refused with a message |  |
| D900 | PASS | Desktop: no JavaScript errors during all desktop tests |  |
| R-UI-sales | PASS | Client B sees only Beta data in "sales" (matches Beta DB oracle) |  |
| R-UI-pnl | PASS | Client B sees only Beta data in "pnl" (matches Beta DB oracle) |  |
| R-UI-stock | PASS | Client B sees only Beta data in "stock" (matches Beta DB oracle) |  |
| R-UI-cust_out | PASS | Client B sees only Beta data in "cust_out" (matches Beta DB oracle) |  |
| R-UI-products | PASS | Client B sees only Beta data in "products" (matches Beta DB oracle) |  |
| R-UI-dd | PASS | Client B dropdowns contain no Alpha customers/products |  |
| R01 | PASS | B REST: cannot read Alpha invoices |  |
| R02 | PASS | B REST: sees exactly its own 1 invoice |  |
| R03 | PASS | B REST: report() with Alpha customer id returns nothing |  |
| R04 | PASS | B REST: report() with no party returns only Beta rows |  |
| R05 | PASS | B REST: cannot insert a customer into Alpha |  |
| R06 | PASS | B REST: cannot update Alpha invoices (0 rows changed, DB unchanged) |  |
| R07 | PASS | B REST: cannot delete Alpha products (DB unchanged) |  |
| R08 | PASS | B REST: cannot read Alpha expenses or payments |  |
| R09 | PASS | B REST: create_invoice with an Alpha product is rejected |  |
| R10 | PASS | Anonymous (no login) cannot read any invoices |  |
| R11 | PASS | A REST: cannot read Beta invoices or customers |  |
| R12 | PASS | Stock unchanged by all blocked attempts (Widget stock = 131) |  |
| R13 | PASS | Founder regression: founder menu intact, no client-only Reports item |  |
| R14 | PASS | Founder regression: Founder dashboard loads with 2 clients |  |
| R15 | PASS | Client and founder pages: no JavaScript errors |  |
| M01 | PASS | Mobile: menu visible and Reports opens by tap |  |
| M02 | PASS | Mobile: every filter control fits inside the 390px screen |  |
| M03 | PASS | Mobile: report runs by tap and matches DB |  |
| M04 | PASS | Mobile: page has no sideways scroll (wide tables scroll inside their own box) |  |
| M-pdf | PASS | Mobile: PDF export by tap downloads a file |  |
| M-xlsx | PASS | Mobile: Excel export by tap downloads a file |  |
| M-csv | PASS | Mobile: CSV export by tap downloads a file |  |
| M05 | PASS | Mobile: Expenses form usable (add and remove a test expense) |  |
| M06 | PASS | Mobile: no JavaScript errors |  |
| XV-collections-csv | PASS | CSV content for "collections": header, 2 rows and every value equal DB rows |  |
| XV-collections-xlsx | PASS | Excel content for "collections": sheet "Report", header, 2 rows, every value equal DB rows |  |
| XV-collections-pdf | PASS | PDF content for "collections": title, business, period, footer, first/last row, totals |  |
| XV-cust_out-csv | PASS | CSV content for "cust_out": header, 2 rows and every value equal DB rows |  |
| XV-cust_out-xlsx | PASS | Excel content for "cust_out": sheet "Report", header, 2 rows, every value equal DB rows |  |
| XV-cust_out-pdf | PASS | PDF content for "cust_out": title, business, period, footer, first/last row, totals |  |
| XV-gst-csv | PASS | CSV content for "gst": header, 3 rows and every value equal DB rows |  |
| XV-gst-xlsx | PASS | Excel content for "gst": sheet "Report", header, 3 rows, every value equal DB rows |  |
| XV-gst-pdf | PASS | PDF content for "gst": title, business, period, footer, first/last row, totals |  |
| XV-lowstock-csv | PASS | CSV content for "lowstock": header, 1 rows and every value equal DB rows |  |
| XV-lowstock-xlsx | PASS | Excel content for "lowstock": sheet "Report", header, 1 rows, every value equal DB rows |  |
| XV-lowstock-pdf | PASS | PDF content for "lowstock": title, business, period, footer, first/last row, totals |  |
| XV-pnl-csv | PASS | CSV content for "pnl": header, 8 rows and every value equal DB rows |  |
| XV-pnl-xlsx | PASS | Excel content for "pnl": sheet "Report", header, 8 rows, every value equal DB rows |  |
| XV-pnl-pdf | PASS | PDF content for "pnl": title, business, period, footer, first/last row, totals |  |
| XV-products-csv | PASS | CSV content for "products": header, 2 rows and every value equal DB rows |  |
| XV-products-xlsx | PASS | Excel content for "products": sheet "Report", header, 2 rows, every value equal DB rows |  |
| XV-products-pdf | PASS | PDF content for "products": title, business, period, footer, first/last row, totals |  |
| XV-purchases-csv | PASS | CSV content for "purchases": header, 3 rows and every value equal DB rows |  |
| XV-purchases-xlsx | PASS | Excel content for "purchases": sheet "Report", header, 3 rows, every value equal DB rows |  |
| XV-purchases-pdf | PASS | PDF content for "purchases": title, business, period, footer, first/last row, totals |  |
| XV-sales-csv | PASS | CSV content for "sales": header, 5 rows and every value equal DB rows |  |
| XV-sales-xlsx | PASS | Excel content for "sales": sheet "Report", header, 5 rows, every value equal DB rows |  |
| XV-sales-pdf | PASS | PDF content for "sales": title, business, period, footer, first/last row, totals |  |
| XV-stock-csv | PASS | CSV content for "stock": header, 2 rows and every value equal DB rows |  |
| XV-stock-xlsx | PASS | Excel content for "stock": sheet "Report", header, 2 rows, every value equal DB rows |  |
| XV-stock-pdf | PASS | PDF content for "stock": title, business, period, footer, first/last row, totals |  |
| XV-sup_pay-csv | PASS | CSV content for "sup_pay": header, 2 rows and every value equal DB rows |  |
| XV-sup_pay-xlsx | PASS | Excel content for "sup_pay": sheet "Report", header, 2 rows, every value equal DB rows |  |
| XV-sup_pay-pdf | PASS | PDF content for "sup_pay": title, business, period, footer, first/last row, totals |  |
