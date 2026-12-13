# Founder Dashboard: automatic client invitation

This is an additive fix for the existing Client Add workflow.

## What changed
- Founder Dashboard now calls the `admin-create-client` Supabase Edge Function.
- The Edge Function verifies the signed-in user's Founder role.
- It invites the client's email through Supabase Auth (the client receives an invitation to set a password).
- It then calls the existing `admin_create_client` database function using the Founder's JWT. Existing business, subscription, profile and audit-log creation remains in that SQL function.
- If database creation fails, the newly invited Auth user is deleted to avoid leaving an orphan account.

No existing Razorpay functions or database tables are changed by this patch. No service-role key is placed in the browser.

## Deploy

1. Make sure `index.html` contains your real Supabase project URL and anon/public key in `CONFIG.URL` and `CONFIG.ANON`. Keep the service-role key out of `index.html`.
2. From this project folder, deploy the new function:
   ```bash
   supabase functions deploy admin-create-client --project-ref YOUR_PROJECT_REF
   ```
3. In Supabase Dashboard → Project Settings → Edge Functions → Secrets (or using the CLI), ensure these secrets exist:
   - `SUPABASE_URL`
   - `SUPABASE_ANON_KEY`
   - `SUPABASE_SERVICE_ROLE_KEY`
   - Optional: `ALLOWED_ORIGIN` set to your Vercel site origin, e.g. `https://your-site.vercel.app`

   CLI example:
   ```bash
   supabase secrets set SUPABASE_URL=https://YOUR_PROJECT.supabase.co SUPABASE_ANON_KEY=YOUR_ANON_KEY SUPABASE_SERVICE_ROLE_KEY=YOUR_SERVICE_ROLE_KEY --project-ref YOUR_PROJECT_REF
   ```
   Never put `SUPABASE_SERVICE_ROLE_KEY` in frontend code or share it publicly.
4. Deploy this updated project folder to Vercel.
5. Test with a new email address that has never been registered in this Supabase project. Sign in to Founder Dashboard → Clients → enter email, business, plan and months → Create client.
6. Confirm the client receives the Supabase invitation email and can set a password. Confirm the business appears in the Founder Clients list.

## Important
- Supabase Auth email delivery must be configured and working for invitation emails. For production, configure custom SMTP in Supabase Auth → SMTP Settings.
- This implementation intentionally uses `inviteUserByEmail`; the client sets their own password from the invitation link. It does not create or expose a default password.
- Existing Auth emails are not silently reassigned to another business. If the email already exists, the function returns a clear error rather than risking an account takeover.
- Test on a new client email first. The uploaded ZIP uses placeholder values for `CONFIG.URL` and `CONFIG.ANON`; restore your actual project URL and anon key before deploying.
