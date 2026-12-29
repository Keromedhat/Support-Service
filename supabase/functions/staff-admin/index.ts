// Supabase Edge Function: staff-admin
// Creates and manages the logins of the merged system. The service-role key lives ONLY here (as a
// function secret); the browser never sees it. Every call is checked against the caller's own token:
// the function asks the database (api.me) whether the caller is a manager, so hiding a menu item is
// not what protects the accounts.
//
// Deploy:  supabase functions deploy staff-admin --project-ref <ref>
// Secrets: supabase secrets set --project-ref <ref>   (SUPABASE_URL / SUPABASE_ANON_KEY are provided
//          automatically; SUPABASE_SERVICE_ROLE_KEY must be set — see the README section)

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.45.4';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

const fail = (code: string, msg: string, status = 200) => json({ ok: false, code, msg }, status);

/** A readable one-time password: no look-alike letters, so it can be read over the phone. */
function tempPassword(): string {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let out = '';
  const bytes = crypto.getRandomValues(new Uint8Array(10));
  for (const b of bytes) out += alphabet[b % alphabet.length];
  return `${out.slice(0, 4)}-${out.slice(4, 7)}-${out.slice(7)}`;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return fail('method', 'POST only', 405);

  const url = Deno.env.get('SUPABASE_URL');
  const anon = Deno.env.get('SUPABASE_ANON_KEY');
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return fail('not_configured', 'The function is missing its Supabase keys.');

  const auth = req.headers.get('Authorization') ?? '';
  if (!auth.startsWith('Bearer ')) return fail('not_signed_in', 'Sign in first.', 401);

  // 1. who is calling? the caller's own token, never the service key
  const asUser = createClient(url, anon, {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
    db: { schema: 'api' },
  });
  const { data: me, error: meErr } = await asUser.from('me').select('*').maybeSingle();
  if (meErr || !me) return fail('not_signed_in', 'Sign in again.', 401);
  // a manager, or a combined account (migration 64: it adds and removes the two lines' accounts)
  const mayManage = me.is_manager === true || me.can_manage_staff === true;
  if (!mayManage) return fail('manager_only', 'Only a manager or a combined account can manage the accounts.', 403);

  const admin = createClient(url, service, { auth: { persistSession: false } });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return fail('bad_request', 'The request is not readable.'); }
  const action = String(body.action ?? '');

  /** The Supabase login id of a staff row (read with the service key; never sent to the browser).
   *  A login deleted in Supabase leaves its id on the row (the account must keep one), so the id is
   *  checked against auth before it is used: a login that is gone is treated as no login. */
  async function authIdOf(staffId: number): Promise<string | null> {
    const { data } = await admin.schema('sst').from('support_team').select('auth_user_id, email, username').eq('id', staffId).maybeSingle();
    const id = (data?.auth_user_id as string) ?? null;
    if (!id) return null;
    const { data: got, error } = await admin.auth.admin.getUserById(id);
    if (error || !got?.user) return null;
    return id;
  }

  /** A combined account may only touch the two lines' accounts: not a manager, not another combined
   *  account, and not itself. The database refuses the same three cases (migration 64). */
  async function refuseTarget(staffId: number): Promise<Response | null> {
    if (me.is_manager === true) return null;
    if (staffId === me.staff_id) return fail('own_account', 'You cannot change your own account.');
    const { data } = await admin.schema('sst').from('support_team')
      .select('user_level_id, access_role').eq('id', staffId).maybeSingle();
    if (!data) return fail('user_not_found', 'Account not found.');
    if (Number(data.user_level_id) === 1 || data.access_role === 'combined') {
      return fail('manager_only', 'Only a manager can change a manager or a combined account.');
    }
    return null;
  }

  /** A link the manager can hand over when the e-mail cannot be sent yet. */
  async function recoveryLink(email: string) {
    const { data, error } = await admin.auth.admin.generateLink({ type: 'recovery', email });
    if (error) return null;
    return data?.properties?.action_link ?? null;
  }

  try {
    if (action === 'create') {
      const fullName = String(body.full_name ?? '').trim();
      const username = String(body.username ?? '').trim().toLowerCase();
      const email = String(body.email ?? '').trim() || `${username}@staff.supportservice.app`;
      // a combined account creates the two lines only, never a manager
      const wanted = Number(body.user_level_id ?? 2);
      const level = me.is_manager === true ? wanted : 2;
      const wantedRole = String(body.access_role ?? (level === 1 ? 'combined' : 'support_service'));
      const role = me.is_manager === true || wantedRole === 'support_service' || wantedRole === 'counselling'
        ? wantedRole : 'support_service';

      // the database validates the name, the username and the e-mail (and refuses a duplicate)
      const { data: check, error: checkErr } = await asUser.rpc('staff_check_new', {
        p_full_name: fullName, p_username: username, p_user_level_id: level, p_email: String(body.email ?? '') || null,
        p_can_use_service_app: Boolean(body.can_use_service_app), p_can_use_counselling_app: Boolean(body.can_use_counselling_app),
        p_person_id: body.person_id ?? null,
      });
      if (checkErr) return fail('error', checkErr.message);
      if (check && check.ok === false) return json(check);

      const password = tempPassword();
      const created = await admin.auth.admin.createUser({ email, password, email_confirm: true });
      if (created.error) {
        const m = created.error.message ?? '';
        if (/already|exists|registered/i.test(m)) return fail('email_taken', 'This e-mail already has a login.');
        return fail('login_failed', m);
      }
      const userId = created.data.user?.id;

      const { data: made, error: makeErr } = await asUser.rpc('server_staff_create', {
        p_by: me.staff_id, p_auth_user_id: userId, p_full_name: fullName, p_username: username,
        p_user_level_id: level, p_email: String(body.email ?? '') || null,
        p_can_use_service_app: Boolean(body.can_use_service_app),
        p_can_use_counselling_app: Boolean(body.can_use_counselling_app),
        p_person_id: body.person_id ?? null,
      });
      if (makeErr || (made && made.ok === false)) {
        await admin.auth.admin.deleteUser(userId);   // never leave a login with no staff row
        return json(made ?? { ok: false, code: 'error', msg: makeErr?.message ?? 'Could not save the account.' });
      }
      // the role the manager picked
      await asUser.rpc('staff_set_role', { p_staff_id: made?.staff_id ?? made?.id ?? null, p_role: role });
      await asUser.rpc('server_staff_reset_password_done', { p_staff_id: made?.staff_id ?? made?.id ?? null, p_by: me.staff_id });

      const link = await recoveryLink(email);
      return json({ ok: true, msg: 'Account created.', username, email, temp_password: password, set_password_link: link });
    }

    if (action === 'reset') {
      const staffId = Number(body.staff_id ?? 0);
      const no = await refuseTarget(staffId); if (no) return no;
      const id = await authIdOf(staffId);
      if (!id) return fail('no_login', 'This account has no login in Supabase: its login was deleted. Create the account again to give it one.');
      const password = tempPassword();
      const upd = await admin.auth.admin.updateUserById(id, { password });
      if (upd.error) return fail('login_failed', upd.error.message);
      await asUser.rpc('server_staff_reset_password_done', { p_staff_id: staffId, p_by: me.staff_id });
      const { data: row } = await admin.schema('sst').from('support_team').select('email').eq('id', staffId).maybeSingle();
      const link = row?.email ? await recoveryLink(String(row.email)) : null;
      return json({ ok: true, msg: 'Password reset.', temp_password: password, set_password_link: link });
    }

    if (action === 'link') {
      const staffId = Number(body.staff_id ?? 0);
      const no = await refuseTarget(staffId); if (no) return no;
      const { data: row } = await admin.schema('sst').from('support_team').select('email').eq('id', staffId).maybeSingle();
      if (!row?.email) return fail('no_email', 'This account has no e-mail, so no link can be made.');
      const link = await recoveryLink(String(row.email));
      if (!link) return fail('link_failed', 'Supabase refused to make the link.');
      return json({ ok: true, msg: 'Link ready.', set_password_link: link });
    }

    if (action === 'disable' || action === 'enable') {
      const staffId = Number(body.staff_id ?? 0);
      const no = await refuseTarget(staffId); if (no) return no;
      const on = action === 'enable';
      const id = await authIdOf(staffId);
      if (id) {
        // a banned login cannot sign in at all, even with the right password
        const upd = await admin.auth.admin.updateUserById(id, { ban_duration: on ? 'none' : '876000h' });
        if (upd.error) return fail('login_failed', upd.error.message);
      }
      const { data: r, error: upErr } = await asUser.rpc('staff_update', { p_staff_id: staffId, p_is_active: on });
      if (upErr) return fail('error', upErr.message);
      if (r && r.ok === false) return json(r);
      return json({ ok: true, msg: on ? 'Account enabled.' : 'Account disabled.' });
    }

    if (action === 'delete') {
      // a manager only: the rule in the database checks it again (migration 66)
      if (me.is_manager !== true) return fail('manager_only', 'Only a manager can delete an account.', 403);
      const { data: r, error: delErr } = await asUser.rpc('staff_delete', { p_staff_id: Number(body.staff_id ?? 0) });
      if (delErr) return fail('error', delErr.message);
      return json(r ?? { ok: false, code: 'error', msg: 'No answer.' });
    }

    if (action === 'set_role') {
      const no = await refuseTarget(Number(body.staff_id ?? 0)); if (no) return no;
      const { data: r } = await asUser.rpc('staff_set_role', { p_staff_id: Number(body.staff_id ?? 0), p_role: String(body.role ?? '') });
      return json(r ?? { ok: false, code: 'error', msg: 'No answer.' });
    }

    return fail('unknown_action', 'Unknown action.');
  } catch (e) {
    return fail('error', String((e as Error)?.message ?? e));
  }
});
