// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {onboard} from '../_shared/seller_core.ts';
serveAuthed((u,b,d)=>onboard({userId:u.id,form:b},d));
