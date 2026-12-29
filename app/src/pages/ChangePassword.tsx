import { useState, type FormEvent } from 'react';
import { useNavigate } from 'react-router-dom';
import { useAuth } from '../lib/auth';
import { useI18n } from '../lib/i18n';
import { Brand, LanguageButton, Notice, PasswordField } from '../components/ui';

/** Change password. "forced" = first sign-in or after a manager reset: no way around it. */
export function ChangePassword({ forced = false }: { forced?: boolean }) {
  const { changePassword, minPasswordLength: n, signOut } = useAuth();
  const { t, codeText } = useI18n();
  const nav = useNavigate();
  const [current, setCurrent] = useState('');
  const [next, setNext] = useState('');
  const [again, setAgain] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [done, setDone] = useState(false);

  async function submit(e: FormEvent) {
    e.preventDefault();
    setError(''); setDone(false);
    if (next.length < n) return setError(t('pwTooShort', { n }));
    if (!/[A-Za-z؀-ۿ]/.test(next) || !/[0-9٠-٩]/.test(next)) return setError(t('pwNeedsMix'));
    if (next !== again) return setError(t('pwNoMatch'));
    if (next === current) return setError(t('pwSameAsOld'));
    setBusy(true);
    const r = await changePassword(current, next);
    setBusy(false);
    if (!r.ok) {
      return setError(r.code === 'wrong_current' ? t('pwWrongCurrent') : r.code === 'network' ? t('networkError') : codeText(r.code, r.msg));
    }
    setCurrent(''); setNext(''); setAgain(''); setDone(true);
    if (forced) nav('/', { replace: true });
  }

  const form = (
    <form className="card narrow" onSubmit={submit} noValidate>
      <h1 className="h1">{forced ? t('mustChangeTitle') : t('changePassword')}</h1>
      {forced && <p className="muted">{t('mustChangeHint')}</p>}
      {error && <Notice kind="error">{error}</Notice>}
      {done && <Notice kind="success">{t('pwChanged')}</Notice>}
      <PasswordField label={t('currentPassword')} value={current} onChange={(e) => setCurrent(e.target.value)} autoComplete="current-password" dir="ltr" />
      <PasswordField label={t('newPassword')} hint={t('passwordRule', { n })} value={next} onChange={(e) => setNext(e.target.value)} autoComplete="new-password" dir="ltr" />
      <PasswordField label={t('confirmPassword')} value={again} onChange={(e) => setAgain(e.target.value)} autoComplete="new-password" dir="ltr" />
      <div className="row">
        <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
        {forced
          ? <button type="button" className="btn btn--ghost" onClick={signOut}>{t('signOut')}</button>
          : <button type="button" className="btn btn--ghost" onClick={() => nav('/')}>{t('cancel')}</button>}
      </div>
    </form>
  );

  if (!forced) return form;
  return (
    <div className="forced">
      <div className="forced__top"><Brand size={36} /><LanguageButton /></div>
      {form}
    </div>
  );
}
