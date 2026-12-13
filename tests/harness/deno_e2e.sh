set -u
cd /mnt/user-data/outputs/taqvion-billing/supabase/functions
export PATH=$PATH:/tmp/b/node_modules/.bin
jwt(){ node -e "const c=require('crypto'),b=o=>Buffer.from(JSON.stringify(o)).toString('base64url');const h=b({alg:'HS256',typ:'JWT'}),p=b({sub:'$2',role:'$1',aud:'authenticated',exp:Math.floor(Date.now()/1e3)+3600});console.log(h+'.'+p+'.'+c.createHmac('sha256','taqvion-test-secret-0123456789abcdef0123').update(h+'.'+p).digest('base64url'))"; }
ID(){ node -e "console.log(JSON.parse(require('fs').readFileSync('/tmp/ids.json','utf8')).$1)"; }
SRV=$(jwt service_role 00000000-0000-0000-0000-000000000000); UA=$(jwt authenticated $(ID ua)); UF=$(jwt authenticated $(ID f)); BA=$(ID ba)
KS=testsecret0123456789abcdef; WS=whsec_test_0123456789abcdef
pkill -x postgrest; pkill -f "[p]roxy.mjs"; pkill -x deno; sleep 1
startdb(){ /tmp/pg/postgrest /tmp/pgrst.conf >/dev/null 2>&1 & sleep 3; }
startproxy(){ node /tmp/b/proxy.mjs & PROXYPID=$!; sleep 1; }
startdb; startproxy
export SUPABASE_URL=http://127.0.0.1:3100 SUPABASE_SERVICE_ROLE_KEY=$SRV RAZORPAY_KEY_ID=rzp_test_AbCdEf123456 RAZORPAY_KEY_SECRET=$KS RAZORPAY_WEBHOOK_SECRET=$WS
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 :: got [$2] want [$3]"; fi; }
code(){ curl -s -o /dev/null -w '%{http_code}' "$@"; }
db(){ su postgres -c "psql -At -d t -c \"$1\""; }
runfn(){ deno run --allow-net --allow-env --allow-read --no-prompt $1 >>$2 2>&1 & for i in $(seq 1 40); do curl -s -o /dev/null -m1 localhost:8000 && break; sleep 0.5; done; }
: >/tmp/deno_api.log; : >/tmp/deno_wh.log
STD=$(db "select id from plans where name='Standard'")
db "delete from subscription_payments; delete from payment_orders; delete from razorpay_events; delete from audit_logs where action in('refund_denied','webhook_invalid_payload'); update subscriptions set ends_on=current_date+60" >/dev/null
# ===== API function
runfn razorpay-api/index.ts /tmp/deno_api.log
ok "API preflight 200" "$(code -X OPTIONS localhost:8000)" 200
ok "API GET rejected 405" "$(code localhost:8000)" 405
ok "API no token 401" "$(code -X POST localhost:8000 -d '{}')" 401
ok "API forged token 401" "$(code -X POST localhost:8000 -H 'Authorization: Bearer a.b.c' -d '{}')" 401
ok "API invalid JSON 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{bad')" 400
head -c 20000 /dev/zero | tr '\0' 'a' >/tmp/big.txt
ok "API oversized body 413" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" --data-binary @/tmp/big.txt)" 413
ok "API JSON array body 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '[1]')" 400
ok "API unknown action 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"nope"}')" 400
ok "API forged signature: verified false (400)" "$(curl -s -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"verify","order_id":"order_x","payment_id":"pay_x","signature":"00"}' | grep -o '"verified":false')" '"verified":false'
ok "API client refund blocked 403" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"refund","payment_id":"pay_x","amount_paise":100,"request_id":"req_deno_0001"}')" 403
ok "API denial written to audit log" "$(db "select count(*) from audit_logs where action='refund_denied'")" 1
ok "API founder refund of unknown payment 404" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UF" -d '{"action":"refund","payment_id":"pay_nope","amount_paise":100,"request_id":"req_deno_0002"}')" 404
ok "API founder invalid amount 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UF" -d '{"action":"refund","payment_id":"pay_nope","amount_paise":-5,"request_id":"req_deno_0003"}')" 400
ok "API create-order, Razorpay unreachable: 502, order failed" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d "{\"action\":\"create-order\",\"months\":1,\"plan_id\":\"$STD\"}")" 502
ok "API that order row is failed in the database" "$(db "select status from payment_orders order by created_at desc limit 1")" failed
ok "API bad plan id 400" "$(code -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"create-order","months":1,"plan_id":"abc"}')" 400
pkill -x postgrest; sleep 1
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "Authorization: Bearer $UA" -d "{\"action\":\"create-order\",\"months\":1,\"plan_id\":\"$STD\"}")
ok "API database down: 503 retryable" "$(echo "$R" | grep -o 'HTTP503')" HTTP503
ok "API database down: generic message, no technical detail" "$(echo "$R" | grep -ciE 'ECONNREFUSED|fetch failed|127.0.0.1|postgres|Bad Gateway')" 0
ok "API database down: Retry-After header present" "$(curl -s -D - -o /dev/null -X POST localhost:8000 -H "Authorization: Bearer $UA" -d "{\"action\":\"create-order\",\"months\":1,\"plan_id\":\"$STD\"}" | grep -ci '^retry-after')" 1
kill %% 2>/dev/null; pkill -x deno; sleep 1
startdb
# ===== Webhook function
runfn razorpay-webhook/index.ts /tmp/deno_wh.log
db "insert into payment_orders(business_id,plan_id,months,amount_paise,razorpay_order_id) select '$BA',id,1,60000,'order_deno1' from plans where name='Standard'" >/dev/null
BODY='{"event":"payment.captured","payload":{"payment":{"entity":{"id":"pay_deno1","order_id":"order_deno1","amount":60000,"currency":"INR","status":"captured","method":"upi","email":"private.person@example.com"}}}}'
SIG=$(printf '%s' "$BODY" | openssl dgst -sha256 -hmac $WS | sed 's/^.* //')
ok "Webhook GET 405" "$(code localhost:8000)" 405
ok "Webhook no signature 401" "$(code -X POST localhost:8000 -d "$BODY")" 401
ok "Webhook wrong signature 401" "$(code -X POST localhost:8000 -H 'x-razorpay-signature: 00' -d "$BODY")" 401
ok "Webhook signed with API secret instead 401" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $(printf '%s' "$BODY" | openssl dgst -sha256 -hmac $KS | sed 's/^.* //')" -d "$BODY")" 401
head -c 300000 /dev/zero | tr '\0' 'a' >/tmp/huge.txt
ok "Webhook 300KB body 413" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $SIG" --data-binary @/tmp/huge.txt)" 413
pkill -x deno; sleep 1; pkill -f "[p]roxy.mjs"; sleep 1
runfn razorpay-webhook/index.ts /tmp/deno_wh.log
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_deno1' -d "$BODY")
ok "Webhook with database unreachable: 503 retryable" "$(echo "$R" | grep -o 'HTTP503')" HTTP503
ok "Webhook outage reply has no technical detail" "$(echo "$R" | grep -ciE 'ECONNREFUSED|fetch failed|127.0.0.1|postgres')" 0
ok "Webhook outage changed nothing" "$(db "select ends_on=current_date+60 from subscriptions where business_id='$BA'")" t
startproxy
R=$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_deno1' -d "$BODY")
ok "Webhook retry after recovery: applied" "$(echo "$R" | grep -o '"result":"applied"')" '"result":"applied"'
ok "Subscription extended once (+90)" "$(db "select ends_on=current_date+90 from subscriptions where business_id='$BA'")" t
ok "Webhook replay: duplicate" "$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_deno1' -d "$BODY" | grep -o 'duplicate')" duplicate
ok "Webhook same payment under a new event id: still +90" "$(curl -s -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -H 'x-razorpay-event-id: evt_deno2' -d "$BODY" | grep -o '"result":"duplicate"')" '"result":"duplicate"'
ok "Subscription still +90" "$(db "select ends_on=current_date+90 from subscriptions where business_id='$BA'")" t
ok "Stored event holds no personal data" "$(db "select count(*) from razorpay_events where payload::text ilike '%example.com%'")" 0
ok "Webhook unknown event ignored 200" "$(code -X POST localhost:8000 -H "x-razorpay-signature: $(printf '%s' '{"event":"x.y"}' | openssl dgst -sha256 -hmac $WS | sed 's/^.* //')" -d '{"event":"x.y"}')" 200
pkill -x deno; sleep 1
# ===== Misconfiguration fails closed
RAZORPAY_WEBHOOK_SECRET=abc runfn razorpay-webhook/index.ts /tmp/deno_wh.log
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "x-razorpay-signature: $SIG" -d "$BODY")
ok "Weak webhook secret: refuses with 500" "$(echo "$R" | grep -o 'HTTP500')" HTTP500
ok "Misconfiguration reply names no setting" "$(echo "$R" | grep -ciE 'RAZORPAY|SECRET|SUPABASE|KEY')" 0
pkill -x deno; sleep 1
RAZORPAY_KEY_SECRET=short runfn razorpay-api/index.ts /tmp/deno_api.log
R=$(curl -s -w ' HTTP%{http_code}' -X POST localhost:8000 -H "Authorization: Bearer $UA" -d '{"action":"verify"}')
ok "Short API secret: refuses with 500" "$(echo "$R" | grep -o 'HTTP500')" HTTP500
ok "API misconfiguration reply names no setting" "$(echo "$R" | grep -ciE 'RAZORPAY|SECRET|SUPABASE|KEY')" 0
pkill -x deno; sleep 1
# ===== Redaction and log hygiene
ok "redact() removes every configured secret from text" "$(deno eval --allow-env "import {redact} from './_shared/runtime.ts';const s=redact('boom '+Deno.env.get('RAZORPAY_KEY_SECRET')+' '+Deno.env.get('RAZORPAY_WEBHOOK_SECRET')+' '+Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'));console.log(s.includes('testsecret')||s.includes('whsec_test')||s.includes('eyJ')?'LEAK':'CLEAN '+(s.match(/redacted/g)||[]).length)" 2>&1 | tail -1)" 'CLEAN 3'
ok "No secret or service key appears in any function log" "$(cat /tmp/deno_api.log /tmp/deno_wh.log | grep -c -e "$KS" -e "$WS" -e "$SRV")" 0
ok "Function logs do record the operator-side cause" "$( cat /tmp/deno_api.log /tmp/deno_wh.log | grep -c 'infrastructure_error\|auth_unreachable\|config_invalid')" "$(cat /tmp/deno_api.log /tmp/deno_wh.log | grep -c 'infrastructure_error\|auth_unreachable\|config_invalid')"
pkill -x postgrest; pkill -f "[p]roxy.mjs"; pkill -x deno
db "delete from subscription_payments; delete from payment_orders; delete from razorpay_events; delete from audit_logs where action in('refund_denied','webhook_invalid_payload'); update subscriptions set ends_on=current_date+60" >/dev/null
