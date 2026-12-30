import { useState, type FormEvent } from 'react';
import { callRule, supabase, type RuleResult } from '../../lib/supabase';
import { rows, useFormat, useLoad } from '../../lib/data';
import { isCombinedViewer, useAuth } from '../../lib/auth';
import { useI18n } from '../../lib/i18n';
import { Chip, Drawer, Empty, Field, Notice, SelectField, Spinner } from '../../components/ui';
import { HubTabs, HUB } from '../../components/hub';

type StaffRow = {
  staff_id: number; user_code: string; username: string; full_name: string; email: string | null; user_level_id: number; user_level: string;
  access_role?: string | null;
  can_use_service_app: boolean; can_use_counselling_app: boolean; must_change_password: boolean; last_login_at: string | null;
  is_active: boolean; person_id: number | null;
};
type Access = 'service' | 'counselling' | 'both';

const accessOf = (s: { can_use_service_app: boolean; can_use_counselling_app: boolean }): Access =>
  s.can_use_service_app && s.can_use_counselling_app ? 'both' : s.can_use_counselling_app ? 'counselling' : 'service';
const flags = (a: Access) => ({ p_can_use_service_app: a !== 'counselling', p_can_use_counselling_app: a !== 'service' });
/** A login linked to an instructor, with no Service / Counselling part: opens only "Course pages". */
const onlyInstructor = (s: StaffRow) => s.user_level_id === 2 && s.person_id !== null && !s.can_use_service_app && !s.can_use_counselling_app;

/** The server's own words when it answers with the catch-all code "error": the generic sentence would
 *  hide the real reason (a foreign key, a constraint, the login of an account that was deleted). */
function sayError(codeText: (code?: string, msg?: string) => string, r: { code?: string; msg?: string }): string {
  if (r.code === 'error' && r.msg) return r.msg;
  return codeText(r.code, r.msg);
}

/** The server part (Edge Function "staff-admin") creates logins and resets passwords. */
async function staffAdmin(body: Record<string, unknown>): Promise<RuleResult> {
  const { data, error } = await supabase.functions.invoke('staff-admin', { body });
  if (error) return { ok: false, code: 'server_part_missing', msg: error.message };
  return data as RuleResult;
}

export function Staff() {
  const { t } = useI18n();
  const f = useFormat();
  const { me } = useAuth();
  const isManager = Boolean(me?.is_manager);
  // the combined account's job is people: it adds a person to Support, to Counselling, or as a manager
  const canMakeManager = isManager || isCombinedViewer(me);
  const [adding, setAdding] = useState(false);
  const [edit, setEdit] = useState<StaffRow | null>(null);
  const [password, setPassword] = useState<{ name: string; username: string; pass: string; link?: string | null } | null>(null);
  const [message, setMessage] = useState('');
  const [showOff, setShowOff] = useState(false);

  const { data, loading, error, reload } = useLoad(async () =>
    rows<StaffRow[]>(await supabase.from('staff_list').select('*').order('is_active', { ascending: false }).order('full_name')), []);
  const shown = (data ?? []).filter((s) => showOff || s.is_active);
  // "worked today" in the centre's own timezone, the manager first
  const dayKey = (iso: string | null) => (iso ? new Date(iso).toLocaleDateString('en-CA', { timeZone: 'Africa/Cairo' }) : '');
  const todayKey = new Date().toLocaleDateString('en-CA', { timeZone: 'Africa/Cairo' });
  const workedToday = (data ?? [])
    .filter((s) => s.last_login_at && dayKey(s.last_login_at) === todayKey)
    .sort((a, b) => (b.user_level_id === 1 ? 1 : 0) - (a.user_level_id === 1 ? 1 : 0)
                 || (b.last_login_at ?? '').localeCompare(a.last_login_at ?? ''));

  function accessChips(s: StaffRow) {
    if (s.user_level_id === 1) return <Chip tone="red">{t('roleManager')}</Chip>;
    if (onlyInstructor(s)) return <Chip tone="neutral">{t('roleInstructor')}</Chip>;
    // the role is named the same three ways everywhere: المساندة، المشورة، مدير
    return <>{s.can_use_service_app && <Chip tone="blue">{t('newKindService')}</Chip>} {s.can_use_counselling_app && <Chip tone="green">{t('newKindCounselling')}</Chip>}</>;
  }

  return (
    <>
      <HubTabs items={HUB.staff} label="staffTab" />
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{t('staffTitle')}</h1>
          <p className="muted">{t('staffHint')}</p>
        </div>
        <button className="btn btn--primary" onClick={() => setAdding(true)}>+ {t('newUser')}</button>
      </header>
      {message && <Notice kind="success">{message}</Notice>}
      {password && (
        <div className="card mt">
          <h2 className="h3">{t('tempPasswordTitle', { name: password.name })}</h2>
          <p>{t('usernameIs')} <strong className="mono">{password.username}</strong></p>
          <p><span className="temp-pass">{password.pass}</span></p>
          <p className="muted small">{t('tempPasswordHint')}</p>
          {password.link && (
            <div className="subform">
              <h3 className="h3">{t('setPasswordLink')}</h3>
              <p className="muted small">{t('setPasswordLinkHint')}</p>
              <p className="mono small" style={{ wordBreak: 'break-all' }}>{password.link}</p>
              <button className="btn btn--ghost btn--small" onClick={() => navigator.clipboard?.writeText(password.link!)}>{t('copy')}</button>
            </div>
          )}
          <button className="btn btn--ghost btn--small" onClick={() => setPassword(null)}>{t('done')}</button>
        </div>
      )}

      {/* who signed in today: the manager first, then the rest by time */}
      <div className="card mt">
        <h2 className="h3">{t('workedToday')}</h2>
        <p className="muted small">{t('workedTodayHint')}</p>
        {workedToday.length === 0 ? <p className="muted">{t('workedTodayNone')}</p> : (
          <ul className="worked">
            {workedToday.map((s) => (
              <li key={s.staff_id}>
                <strong>{s.full_name}</strong>
                {s.staff_id === me?.staff_id && <Chip tone="blue">{t('youChip')}</Chip>}
                {accessChips(s)}
                <span className="muted small">{f.dateTime(s.last_login_at)}</span>
              </li>
            ))}
          </ul>
        )}
      </div>

      <div className="toolbar">
        <label className="check"><input type="checkbox" checked={showOff} onChange={(e) => setShowOff(e.target.checked)} /> {t('showDisabled')}</label>
      </div>
      {error && <Notice kind="error">{error}</Notice>}
      <div className="card card--flush">
        {loading && !data ? <div className="pad"><Spinner /></div> : shown.length === 0 ? <Empty>{t('noStaff')}</Empty> : (
          <table className="table">
            <thead><tr><th>{t('name')}</th><th>{t('username')}</th><th>{t('access')}</th><th className="hide-sm">{t('lastLogin')}</th><th></th></tr></thead>
            <tbody>
              {shown.map((s) => (
                <tr key={s.staff_id}>
                  <td><strong>{s.full_name}</strong> <span className="muted small mono">{s.user_code}</span>
                    {!s.is_active && <> <Chip tone="grey">{t('disabled')}</Chip></>}
                    {s.must_change_password && s.is_active && <div className="small text-amber">{t('mustChangeYet')}</div>}</td>
                  <td className="mono">{s.username}</td>
                  <td>{accessChips(s)}</td>
                  <td className="hide-sm">{f.dateTime(s.last_login_at)}</td>
                  <td>{s.staff_id !== me?.staff_id && (isManager || (s.user_level_id !== 1 && s.access_role !== 'combined'))
                        && <button className="btn btn--ghost btn--small" onClick={() => setEdit(s)}>{t('edit')}</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {adding && <NewUser isManager={canMakeManager} onClose={() => setAdding(false)}
                          onSaved={(name, username, pass, link) => { setAdding(false); setPassword({ name, username, pass, link }); reload(); }} />}
      {edit && <EditUser s={edit} isManager={isManager} onClose={() => setEdit(null)}
                         onSaved={(msg) => { setEdit(null); setMessage(msg); reload(); }}
                         onPassword={(pass) => { setEdit(null); setPassword({ name: edit.full_name, username: edit.username, pass }); reload(); }} />}
    </>
  );
}

function AccessChoice({ value, onChange }: { value: Access; onChange: (a: Access) => void }) {
  const { t } = useI18n();
  const opts: [Access, string][] = [['service', t('accessService')], ['counselling', t('accessCounselling')], ['both', t('accessBoth')]];
  return (
    <div className="field">
      <span className="field__label">{t('access')} *</span>
      <div className="segmented" role="radiogroup" aria-label={t('access')}>
        {opts.map(([v, label]) => (
          <button key={v} type="button" role="radio" aria-checked={value === v} className={value === v ? 'is-on' : ''} onClick={() => onChange(v)}>{label}</button>
        ))}
      </div>
    </div>
  );
}

function NewUser({ isManager, onClose, onSaved }:
  { isManager: boolean; onClose: () => void; onSaved: (name: string, username: string, pass: string, link?: string | null) => void }) {
  const { t, codeText } = useI18n();
  const [name, setName] = useState('');
  const [username, setUsername] = useState('');
  const [email, setEmail] = useState('');
  // three kinds only: the support line, the counselling line, and the manager (who has both)
  const [kind, setKind] = useState<'support_service' | 'counselling' | 'manager'>('support_service');
  const manager = kind === 'manager';
  const [access, setAccess] = useState<Access>('service');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!name.trim()) return setError(codeText('name_required'));
    if (!/^[a-z0-9._-]{3,30}$/.test(username.trim().toLowerCase())) return setError(codeText('username_invalid'));
    setError(''); setBusy(true);
    // the manager is the "combined" role in the database: both lines, and the manager level
    const fl = manager
      ? { p_can_use_service_app: true, p_can_use_counselling_app: true }
      : kind === 'counselling'
        ? { p_can_use_service_app: false, p_can_use_counselling_app: true }
        : { p_can_use_service_app: true, p_can_use_counselling_app: false };
    const r = await staffAdmin({
      action: 'create', full_name: name.trim(), username: username.trim().toLowerCase(), email: email.trim() || null,
      user_level_id: manager ? 1 : 2, access_role: manager ? 'combined' : kind,
      can_use_service_app: fl.p_can_use_service_app, can_use_counselling_app: fl.p_can_use_counselling_app,
      person_id: null,
    });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    onSaved(name.trim(), username.trim().toLowerCase(), String(r.temp_password), (r.set_password_link as string) ?? null);
  }

  return (
    <Drawer title={t('newUser')} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <Field label={t('fullName') + ' *'} value={name} onChange={(e) => setName(e.target.value)} autoFocus />
        <Field label={t('username') + ' *'} hint={t('usernameRule')} value={username} onChange={(e) => setUsername(e.target.value)} dir="ltr" autoComplete="off" />
        <Field label={t('emailOptional')} type="email" value={email} onChange={(e) => setEmail(e.target.value)} dir="ltr" />
        <div className="segmented" role="radiogroup" aria-label={t('userLevel')}>
          {(isManager
            ? ([['support_service', t('newKindService')], ['counselling', t('newKindCounselling')], ['manager', t('newKindManager')]] as const)
            : ([['support_service', t('newKindService')], ['counselling', t('newKindCounselling')], ['manager', t('newKindManager')]] as const)).map(([k, label]) => (
            <button key={k} type="button" role="radio" aria-checked={kind === k} className={kind === k ? 'is-on' : ''} onClick={() => setKind(k)}>{label}</button>
          ))}
        </div>
        {manager && <p className="muted small">{t('managerAllAccess')}</p>}
        <p className="muted small">{t('newUserHint')}</p>
        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('createUser')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

function EditUser({ s, isManager, onClose, onSaved, onPassword }:
  { s: StaffRow; isManager: boolean; onClose: () => void; onSaved: (msg: string) => void; onPassword: (pass: string, link?: string | null) => void }) {
  const { t, codeText } = useI18n();
  const [access, setAccess] = useState<Access>(accessOf(s));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [confirmDel, setConfirmDel] = useState(false);

  async function run(args: Record<string, unknown>, msg: string) {
    setBusy(true); setError('');
    const r = await callRule('staff_update', { p_staff_id: s.staff_id, ...args });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    onSaved(msg);
  }
  const [link, setLink] = useState('');
  async function reset() {
    setBusy(true); setError('');
    const r = await staffAdmin({ action: 'reset', staff_id: s.staff_id });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    onPassword(String(r.temp_password), (r.set_password_link as string) ?? null);
  }
  async function makeLink() {
    setBusy(true); setError(''); setLink('');
    const r = await staffAdmin({ action: 'link', staff_id: s.staff_id });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    setLink(String(r.set_password_link ?? ''));
  }
  /** Delete for good: the server deletes the login, moves the money rows to another manager and
   *  clears the rest (migration 66). It refuses the last manager and the account that is asking. */
  async function remove() {
    setBusy(true); setError('');
    const r = await staffAdmin({ action: 'delete', staff_id: s.staff_id });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    onSaved(t('userDeleted'));
  }
  async function setActive(on: boolean) {
    setBusy(true); setError('');
    const r = await staffAdmin({ action: on ? 'enable' : 'disable', staff_id: s.staff_id });
    setBusy(false);
    if (!r.ok) return setError(sayError(codeText, r));
    onSaved(on ? t('userEnabled') : t('userDisabled'));
  }

  return (
    <Drawer title={s.full_name} subtitle={`${s.username} · ${s.user_code}`} onClose={onClose}>
      {error && <Notice kind="error">{error}</Notice>}
      {isManager && s.user_level_id === 2 && s.is_active && !onlyInstructor(s) && (
        <RolePicker staffId={s.staff_id} current={s.access_role ?? 'support_service'} onSaved={() => onSaved(t('accessSaved'))} />
      )}
      {isManager && s.user_level_id === 2 && s.is_active && !onlyInstructor(s) && (
        <div className="subform">
          <AccessChoice value={access} onChange={setAccess} />
          <button className="btn btn--primary btn--small" disabled={busy || access === accessOf(s)} onClick={() => run(flags(access), t('accessSaved'))}>{t('save')}</button>
        </div>
      )}
      {s.is_active && (
        <div className="subform">
          <h3 className="h3">{t('resetPassword')}</h3>
          <p className="muted small">{t('resetPasswordHint')}</p>
          <button className="btn btn--ghost btn--small" disabled={busy} onClick={reset}>{t('resetPassword')}</button>
          <button className="btn btn--ghost btn--small" disabled={busy} onClick={makeLink}>{t('setPasswordLink')}</button>
          {link && <p className="mono small" style={{ wordBreak: 'break-all' }}>{link}</p>}
        </div>
      )}
      <div className={`subform${s.is_active ? ' subform--danger' : ''}`}>
        <h3 className="h3">{s.is_active ? t('disableUser') : t('enableUser')}</h3>
        <p className="muted small">{s.is_active ? t('disableHint') : t('enableHint')}</p>
        <button className={`btn btn--small ${s.is_active ? 'btn--danger' : 'btn--primary'}`} disabled={busy}
                onClick={() => setActive(!s.is_active)}>
          {s.is_active ? t('disableUser') : t('enableUser')}
        </button>
      </div>
      {isManager && (
        <div className="subform subform--danger">
          <h3 className="h3">{t('deleteUser')}</h3>
          <p className="muted small">{t('deleteUserHint')}</p>
          {!confirmDel ? (
            <button className="btn btn--small btn--danger" disabled={busy} onClick={() => setConfirmDel(true)}>{t('deleteUser')}</button>
          ) : (
            <>
              <Notice kind="error">{t('deleteUserWarn')}</Notice>
              <div className="row">
                <button className="btn btn--small btn--danger" disabled={busy} onClick={remove}>{busy ? t('saving') : t('deleteUserConfirm')}</button>
                <button type="button" className="btn btn--small btn--ghost" disabled={busy} onClick={() => setConfirmDel(false)}>{t('cancel')}</button>
              </div>
            </>
          )}
        </div>
      )}
    </Drawer>
  );
}


/** The merged role of the account: the courses part, the centre, or both. */
function RolePicker({ staffId, current, onSaved }: { staffId: number; current: string; onSaved: () => void }) {
  const { t, codeText } = useI18n();
  const [role, setRole] = useState(current);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState('');
  const { data } = useLoad(async () => rows<{ code: string; name_ar: string; name_en: string }[]>(
    await supabase.from('staff_roles').select('*')), []);
  const save = async () => {
    setBusy(true); setMsg('');
    const { data: r, error: err } = await supabase.rpc('staff_set_role', { p_staff_id: staffId, p_role: role });
    setBusy(false);
    if (err) return setMsg(err.message);
    const res = r as { ok?: boolean; msg?: string; code?: string };
    if (!res?.ok) return setMsg(sayError(codeText, { code: res?.code, msg: res?.msg }));
    setMsg(t('accessSaved')); onSaved();
  };
  return (
    <div className="subform">
      <h3 className="h3">{t('partAccess')}</h3>
      <p className="muted small">Support service · Counselling · Combined</p>
      <select className="field__input field__select" value={role} onChange={(e) => setRole(e.target.value)}>
        {(data ?? []).map((r) => <option key={r.code} value={r.code}>{r.name_ar} / {r.name_en}</option>)}
        {(data ?? []).length === 0 && <option value={role}>{role}</option>}
      </select>
      {msg && <p className="muted small">{msg}</p>}
      <button className="btn btn--primary btn--small" disabled={busy || role === current} onClick={save}>{t('save')}</button>
    </div>
  );
}
