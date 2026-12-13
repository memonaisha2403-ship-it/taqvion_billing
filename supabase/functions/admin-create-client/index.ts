// Founder-only endpoint: invite a client to Supabase Auth, then create their
// business/subscription/profile through the existing admin_create_client RPC.
import { createClient } from 'npm:@supabase/supabase-js@2';

const URL = Deno.env.get('SUPABASE_URL') || '';
const ANON = Deno.env.get('SUPABASE_ANON_KEY') || '';
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '';
const ORIGIN = Deno.env.get('ALLOWED_ORIGIN') || '*';
const CORS = {
  'Access-Control-Allow-Origin': ORIGIN,
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
};
const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return reply(405, { error: 'Method not allowed' });
  if (!URL || !ANON || !SERVICE) return reply(500, { error: 'Client creation service is not configured.' });

  const authorization = req.headers.get('Authorization') || '';
  const token = authorization.replace(/^Bearer\s+/i, '');
  if (!token || token.length > 4096) return reply(401, { error: 'Please sign in again.' });

  let body: any;
  try {
    const raw = await req.text();
    if (raw.length > 12000) return reply(413, { error: 'Request too large.' });
    body = JSON.parse(raw);
  } catch {
    return reply(400, { error: 'Invalid request.' });
  }

  const email = String(body.email || '').trim().toLowerCase();
  const business = String(body.business || '').trim();
  const plan = String(body.plan || '').trim();
  const months = Number(body.months);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254)
    return reply(400, { error: 'Enter a valid client email address.' });
  if (!business || business.length > 160)
    return reply(400, { error: 'Enter a valid business name (maximum 160 characters).' });
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(plan))
    return reply(400, { error: 'Select a valid subscription plan.' });
  if (!Number.isInteger(months) || months < 1 || months > 120)
    return reply(400, { error: 'Months must be between 1 and 120.' });

  const admin = createClient(URL, SERVICE, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await admin.auth.getUser(token);
  if (authError || !authData.user) return reply(401, { error: 'Your session is invalid. Please sign in again.' });

  const { data: profile, error: profileError } = await admin
    .from('profiles').select('role').eq('id', authData.user.id).maybeSingle();
  if (profileError) return reply(500, { error: 'Could not verify Founder access.' });
  if (profile?.role !== 'founder') return reply(403, { error: 'Founder access required.' });

  // Supabase sends the client an invitation email to set their own password.
  const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email);
  if (inviteError || !invited.user) {
    const message = String(inviteError?.message || '');
    if (/already|registered|exists/i.test(message))
      return reply(409, { error: 'This email already has a Supabase Auth account. Use a different email or link the existing account.' });
    return reply(400, { error: inviteError?.message || 'Could not send the client invitation.' });
  }

  // Call the existing RPC with the Founder JWT so auth.uid() and is_founder()
  // continue to work exactly as they do in the current database function.
  const caller = createClient(URL, ANON, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: businessId, error: rpcError } = await caller.rpc('admin_create_client', {
    p_email: email,
    p_business: business,
    p_plan: plan,
    p_months: months,
  });

  if (rpcError) {
    // The Auth account was created by this request; remove it if the DB step fails.
    await admin.auth.admin.deleteUser(invited.user.id);
    return reply(400, { error: rpcError.message || 'Could not create the client business.' });
  }

  return reply(200, { success: true, business_id: businessId, invited_email: email });
});
