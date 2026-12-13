// Public endpoint called by Razorpay. Deploy with --no-verify-jwt. Trust comes only from the HMAC signature of the raw body.
import {serveWebhook} from '../_shared/seller_runtime.ts';
import {webhook} from '../_shared/seller_core.ts';
serveWebhook((i,d)=>webhook(i,d));
