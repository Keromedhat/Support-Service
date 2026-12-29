import { useEffect, useState, type FormEvent } from 'react';
import { useNavigate } from 'react-router-dom';
import { callRule, isConfigured, supabase } from '../lib/supabase';
import { useI18n } from '../lib/i18n';
import { Brand, LanguageButton, Notice, PasswordField } from '../components/ui';

/** The page the reset link opens: set a new password for the account the link belongs to. */
export function ResetPassword() {
  const { lang, t } = useI18n();
  const ar = lang === 'ar';
  const nav = useNavigate();
  const [ready, setReady] = useState<'checking' | 'ok' | 'noLink'>('checking');
  const [pass, setPass] = useState('');
  const [again, setAgain] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [done, setDone] = useState(false);

  useEffect(() => {
    (async () => {
      if (!isConfigured) { setReady('noLink'); return; }
      // the Supabase client reads the recovery link from the address and keeps a short session
      const { data } = await supabase.auth.getSession();
      setReady(data.session ? 'ok' : 'noLink');
    })();
  }, []);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (pass.length < 8) { setError(ar ? 'كلمة السر لازم ٨ حروف على الأقل.' : 'At least 8 characters.'); return; }
    if (pass !== again) { setError(ar ? 'الكلمتين مش زي بعض.' : 'The two passwords do not match.'); return; }
    setBusy(true); setError('');
    const upd = await supabase.auth.updateUser({ password: pass });
    if (upd.error) {
      setBusy(false);
      setError(/same|weak|characters/i.test(upd.error.message)
        ? (ar ? 'كلمة السر ضعيفة أو مستخدمة قبل كده. جرّب واحدة أقوى.' : 'The password is weak or was used before.')
        : upd.error.message);
      return;
    }
    // tell the database the password was changed (clears "must change password")
    await callRule('password_changed');
    setBusy(false);
    setDone(true);
    setTimeout(() => nav('/', { replace: true }), 1800);
  }

  return (
    <div className="signin">
      <div className="signin__card">
        <div className="signin__head"><Brand size={44} /><LanguageButton /></div>
        <h1 className="h1">{ar ? 'كلمة سر جديدة' : 'A new password'}</h1>
        {ready === 'checking' && <p className="muted">{t('loading')}</p>}
        {ready === 'noLink' && (
          <>
            <Notice kind="error">{ar
              ? 'الرابط ده مش صالح أو انتهت صلاحيته. اطلب رابط جديد من صفحة «نسيت كلمة السر».'
              : 'This link is not valid or has expired. Ask for a new one from the "Forgot your password" page.'}</Notice>
            <p className="small"><a href="/forgot-password">← {ar ? 'اطلب رابط جديد' : 'Ask for a new link'}</a></p>
          </>
        )}
        {ready === 'ok' && (done ? (
          <Notice kind="success">{ar ? 'اتغيرت كلمة السر. بنفتح النظام…' : 'Password changed. Opening the system…'}</Notice>
        ) : (
          <form onSubmit={submit}>
            {error && <Notice kind="error">{error}</Notice>}
            <PasswordField label={ar ? 'كلمة السر الجديدة' : 'New password'} value={pass}
                           onChange={(e) => setPass(e.target.value)} autoComplete="new-password" autoFocus />
            <PasswordField label={ar ? 'تأكيد كلمة السر' : 'Confirm the password'} value={again}
                           onChange={(e) => setAgain(e.target.value)} autoComplete="new-password" />
            <button className="btn btn--primary" disabled={busy || !pass || !again}>{busy ? '…' : (ar ? 'احفظ' : 'Save')}</button>
          </form>
        ))}
      </div>
    </div>
  );
}
