// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {order} from '../_shared/seller_core.ts';
serveAuthed((u,b,d)=>order({userId:u.id,invoiceId:b.invoice_id,idem:b.idempotency_key},d));
