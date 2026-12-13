// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {status} from '../_shared/seller_core.ts';
serveAuthed((u,_b,d)=>status({userId:u.id},d),10000);
