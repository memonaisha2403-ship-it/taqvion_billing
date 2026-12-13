// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {refund} from '../_shared/seller_core.ts';
serveAuthed((u,b,d)=>refund({userId:u.id,transactionId:b.transaction_id,amountPaise:b.amount_paise,reason:b.reason,requestId:b.request_id},d),10000);
