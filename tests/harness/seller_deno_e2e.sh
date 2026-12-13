set -u
cd /mnt/user-data/outputs/taqvion-billing/supabase/functions
export PATH=$PATH:/tmp/b/node_modules/.bin
jwt(){ node -e "const c=require('crypto'),b=o=>Buffer.from(JSON.stringify(o)).toString('base64url');const h=b({alg:'HS256',typ:'JWT'}),p=b({sub:'$2',role:'$1',aud:'authenticated',exp:Math.floor(Date.now()/1e3)+3600});console.log(h+'.'+p+'.'+c.createHmac('sha256','taqvion-test-secret-0123456789abcdef0123').update(h+'.'+p).digest('base64url'))"; }
ID(){ node -e "console.log(JSON.parse(require('fs').readFileSync('/tmp/ids.json','utf8')).$1)"; }
SRV=$(jwt service_role 00000000-0000-0000-0000-000000000000); UA=$(jwt authenticated $(ID ua)); UB=$(jwt authenticated $(ID ub)); UF=$(jwt authenticated $(ID f)); BA=$(ID ba)
KS=testsecret0123456789abcdef; SWS=sellerwhsec_0123456789abcdef; PAN=ABCDE1234F; ACCNO=1234567890123456
pkill -x postgrest; pkill -f "[p]roxy.mjs"; pkill -x deno; sleep 0.3
startdb(){ /tmp/pg/postgrest /tmp/pgrst.conf >/dev/null 2>&1 & sleep 2; }
startproxy(){ node /tmp/b/proxy.mjs & sleep 1; }
startdb; startproxy
export SUPABASE_URL=http://127.0.0.1:3100 SUPABASE_SERVICE_ROLE_KEY=$SRV RAZORPAY_KEY_ID=rzp_test_AbCdEf123456 RAZORPAY_KEY_SECRET=$KS RAZORPAY_WEBHOOK_SECRET=whsec_test_0123456789abcdef RAZORPAY_SELLER_WEBHOOK_SECRET=$SWS
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 :: got [$2] want [$3]"; fi; }
code(){ curl -s -o /dev/null -w '%{http_code}' "$@"; }
db(){ su postgres -c "psql -At -d t -c \"$1\""; }
runfn(){ deno run --allow-net --allow-env --allow-read --no-prompt $1 >>$2 2>&1 & for i in $(seq 1 40); do curl -s -o /dev/null -m1 localhost:8000 && break; sleep 0.5; done; }
: >/tmp/sdeno.log
db "delete from seller_payment_refunds; delete from seller_payment_transfers; delete from seller_payment_transactions; delete from seller_payment_onboarding; delete from seller_payment_webhook_events; delete from seller_payment_audit_logs; delete from seller_payment_accounts" >/dev/null
db "insert into seller_payment_accounts(client_id,razorpay_account_id,status,product_id,connected_at) values('$BA','acc_AAAAAAAAAA0001','under_review','acc_prd_x',now())" >/dev/null
sigf(){ printf '%s' "$1" | openssl dgst -sha256 -hmac "$2" | sed 's/^.* //'; }
NOW=$(date +%s)
BODY='{"entity":"event","event":"product.route.activated","payload":{"merchant_product":{"entity":{"id":"acc_prd_x","merchant_id":"acc_AAAAAAAAAA0001","activation_status":"activated"}}},"created_at":'$NOW'}'
SIG=$(sigf "$BODY" $SWS)
# ===== webhook
runfn seller-razorpay-webhook/index.ts /tmp/sdeno.log
ok "Webhook GET 405" "$(code localhost:8000)" 405
ok "Webhook no signature 401" "$(code -X POST localhost:8000 -d "$BODY")" 401
ok "Webhook signed with the SUBSCRIPTION webhook secret: 401" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $(sigf "$BODY" whsec_test_0123456789abcdef)" -d "$BODY")" 401
ok "Webhook signed with the API secret: 401" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $(sigf "$BODY" $KS)" -d "$BODY")" 401
head -c 300000 /dev/zero | tr '\0' 'a' >/tmp/huge2.txt
ok "Webhook 300KB body 413" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $SIG" --data-binary @/tmp/huge2.txt)" 413
ok "Webhook unknown event ignored 200" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $(sigf '{"event":"x.y"}' $SWS)" -d '{"event":"x.y"}')" 200
R=$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_sd1' -d "$BODY")
ok "Webhook product.route.activated applied" "$(echo "$R" | grep -o '"result":"applied"')" '"result":"applied"'
ok "Seller account became activated in the database" "$(db "select status from seller_payment_accounts where client_id='$BA'")" activated
ok "Webhook replay is a duplicate" "$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_sd1' -d "$BODY" | grep -o duplicate)" duplicate
OLD='{"entity":"event","event":"product.route.needs_clarification","payload":{"merchant_product":{"entity":{"id":"acc_prd_x","merchant_id":"acc_AAAAAAAAAA0001","activation_status":"needs_clarification"}}},"created_at":'$((NOW-600))'}'
ok "Older out-of-order event ignored (account stays activated)" "$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $(sigf "$OLD" $SWS)" -H 'x-razorpay-event-id: evt_sd2' -d "$OLD" | grep -o 'ignored_old')" ignored_old
ok "Account still activated" "$(db "select status from seller_payment_accounts where client_id='$BA'")" activated
pkill -x postgrest; sleep 0.5
SUS='{"entity":"event","event":"account.suspended","payload":{"account":{"entity":{"id":"acc_AAAAAAAAAA0001","status":"suspended"}}},"created_at":'$((NOW+30))'}'
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "x-razorpay-signature: $(sigf "$SUS" $SWS)" -H 'x-razorpay-event-id: evt_sd3' -d "$SUS")
ok "Webhook with database down: 503 retryable" "$(echo "$R" | grep -o 'HTTP503')" HTTP503
ok "Outage reply has no technical detail" "$(echo "$R" | grep -ciE 'ECONNREFUSED|fetch failed|127.0.0.1|postgres')" 0
startdb
R=$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $(sigf "$SUS" $SWS)" -H 'x-razorpay-event-id: evt_sd3' -d "$SUS")
ok "Retry after recovery applies the suspension" "$(echo "$R" | grep -o '"result":"applied"')" '"result":"applied"'
ok "Suspension switched payments off" "$(db "select status||'|'||payments_enabled from seller_payment_accounts where client_id='$BA'")" 'suspended|false'
pkill -x deno; sleep 0.3
RAZORPAY_SELLER_WEBHOOK_SECRET=abc runfn seller-razorpay-webhook/index.ts /tmp/sdeno.log
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -d "$BODY")
ok "Weak webhook secret: fails closed 500" "$(echo "$R" | grep -o 'HTTP500')" HTTP500
ok "Misconfiguration reply names no setting" "$(echo "$R" | grep -ciE 'RAZORPAY|SECRET|SUPABASE|KEY')" 0
pkill -x deno; sleep 0.3
# ===== authenticated functions
db "update seller_payment_accounts set status='activated',payments_enabled=true where client_id='$BA'" >/dev/null
runfn seller-razorpay-account/index.ts /tmp/sdeno.log
ok "Account: GET 405" "$(code localhost:8000)" 405
ok "Account: no token 401" "$(code -X POST localhost:8000 -d '{}')" 401
ok "Account: forged token 401" "$(code -X POST localhost:8000 -H 'Authorization: Bearer a.b.c' -d '{}')" 401
ok "Account: oversized body 413" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" --data-binary @/tmp/big.txt)" 413
ok "Account: invalid JSON 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{bad')" 400
ok "Account: seller A sees its own state" "$(curl -s -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"get"}' | grep -o '"status":"activated"')" '"status":"activated"'
ok "Account: seller B (not connected) sees not_connected, never A's state" "$(curl -s -X POST localhost:8000 -H "Authorization: Bearer $UB" -d '{"action":"get"}' | grep -o 'not_connected')" not_connected
ok "Account: founder is refused (no client business) 403" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UF" -d '{"action":"set_enabled","enabled":true}')" 403
ok "Account: non-boolean enabled value rejected 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"set_enabled","enabled":"yes"}')" 400
pkill -x postgrest; sleep 0.5
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"get"}')
ok "Account: database down gives 503" "$(echo "$R" | grep -o 'HTTP503')" HTTP503
ok "Account: outage reply is generic" "$(echo "$R" | grep -ciE 'ECONNREFUSED|fetch failed|127.0.0.1|postgres|Bad Gateway')" 0
startdb; pkill -x deno; sleep 0.3
runfn seller-razorpay-order/index.ts /tmp/sdeno.log
ok "Order: another seller's / unknown invoice 404" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"invoice_id":"11111111-2222-4333-8444-555555555555"}')" 404
ok "Order: malformed invoice id 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"invoice_id":"abc"}')" 400
ok "Order: seller not connected is refused 409" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UB" -d '{"invoice_id":"11111111-2222-4333-8444-555555555555"}')" 409
pkill -x deno; sleep 0.3
runfn seller-razorpay-refund/index.ts /tmp/sdeno.log
ok "Refund: unknown transaction 404 (ownership enforced)" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"transaction_id":"11111111-2222-4333-8444-555555555555","amount_paise":100,"request_id":"req_sd_0001"}')" 404
ok "Refund: invalid amount 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"transaction_id":"11111111-2222-4333-8444-555555555555","amount_paise":-5,"request_id":"req_sd_0002"}')" 400
pkill -x deno; sleep 0.3
db "delete from seller_payment_accounts where client_id='$BA'" >/dev/null
runfn seller-razorpay-onboard/index.ts /tmp/sdeno.log
FORM='{"business_type":"proprietorship","legal_business_name":"Alpha Traders Ltd","email":"owner@alpha.example","phone":"9876543210","pan":"'$PAN'","tnc_accepted":true,"settlement":{"method":"bank_account","account_number":"'$ACCNO'","ifsc":"HDFC0000317","beneficiary_name":"Alpha Traders"},"account":"acc_EVIL"}'
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "Authorization: Bearer $UA" -d "$FORM")
ok "Onboard: Razorpay unreachable gives retryable 202 and keeps the attempt" "$(echo "$R" | grep -o 'HTTP202')" HTTP202
ok "Onboard: attempt stored as submitted" "$(db "select status from seller_payment_onboarding order by created_at desc limit 1")" submitted
ok "Onboard: invalid PAN rejected 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d "${FORM/$PAN/bad}")" 400
ok "Onboard: PAN and bank account never stored in the database" "$(db "select count(*) from (select row_to_json(t)::text x from seller_payment_onboarding t union all select row_to_json(a)::text from seller_payment_accounts a union all select row_to_json(l)::text from seller_payment_audit_logs l) q where x like '%$PAN%' or x like '%$ACCNO%'")" 0
pkill -x deno; sleep 0.3; pkill -x postgrest; pkill -f "[p]roxy.mjs"
ok "No PAN, bank account, API secret, webhook secret or service key in any function log" "$(grep -c -e "$PAN" -e "$ACCNO" -e "$KS" -e "$SWS" -e "$SRV" /tmp/sdeno.log)" 0
db "delete from seller_payment_refunds; delete from seller_payment_transfers; delete from seller_payment_transactions; delete from seller_payment_onboarding; delete from seller_payment_webhook_events; delete from seller_payment_audit_logs; delete from seller_payment_accounts" >/dev/null
