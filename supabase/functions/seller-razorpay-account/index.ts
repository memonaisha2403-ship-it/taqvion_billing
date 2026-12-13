// Authenticated seller endpoint. Part of the additive Razorpay Route feature.
import {serveAuthed} from '../_shared/seller_runtime.ts';
import {account} from '../_shared/seller_core.ts';
serveAuthed((u,b,d)=>account({userId:u.id,action:b.action,enabled:b.enabled},d));
