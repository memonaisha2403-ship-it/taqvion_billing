// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {transfer} from '../_shared/seller_core.ts';
serveAuthed((u,b,d)=>transfer({userId:u.id,order_id:b.order_id,payment_id:b.payment_id,signature:b.signature,action:b.action,transactionId:b.transaction_id},d),10000);
