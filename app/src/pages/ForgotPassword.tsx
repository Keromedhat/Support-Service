import { useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { isConfigured, loginEmail, supabase } from '../lib/supabase';
import { useI18n } from '../lib/i18n';
import { Brand, Field, LanguageButton, Notice } from '../components/ui';

/** «نسيت كلمة السر»: Supabase sends the reset link. Nothing is changed here.
 *  If the project has no SMTP yet, Supabase answers with an error and the screen says so in Arabic. */
export function ForgotPassword() {
  const { t, lang } = useI18n();
  const ar = lang === 'ar';
  const [who, setWho] = useState('');
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    const value = who.trim();
    if (!value) { setError(ar ? 'اكتب اسم المستخدم أو الإيميل.' : 'Write your username or e-mail.'); return; }
    setBusy(true); setError('');
    // a username is turned into the address the account signs in with
    const email = value.includes('@') ? value : loginEmail(value);
    const { error: err } = await supabase.auth.resetPasswordForEmail(email, {
      redirectTo: `${window.location.origin}/reset-password`,
    });
    setBusy(false);
    if (err) {
      const msg = err.message ?? '';
      if (/rate|too many/i.test(msg)) {
        setError(ar ? 'طلبت كتير في وقت قصير. استنى دقيقة وجرّب تاني.' : 'Too many attempts. Wait a minute and try again.');
      } else if (/smtp|sending|email|mail/i.test(msg) || err.status === 500) {
        setError(ar
          ? 'إرسال الإيميل مش متظبط في Supabase لسه. المدير لازم يظبط SMTP من Project Settings ← Authentication ← SMTP، وبعدها الإيميل هيتبعت.'
          : 'E-mail delivery is not set up in Supabase yet. An admin must configure SMTP under Project Settings → Authentication → SMTP.');
      } else {
        setError(msg);
      }
      return;
    }
    setSent(true);
  }

  return (
    <div className="signin">
      <div className="signin__card">
        <div className="signin__head"><Brand size={44} /><LanguageButton /></div>
        <h1 className="h1">{ar ? 'نسيت كلمة السر' : 'Forgot your password'}</h1>
        <p className="muted">{ar
          ? 'اكتب اسم المستخدم أو الإيميل، ولو الإيميل مسجل هيوصلك رابط تغيّر منه كلمة السر.'
          : 'Write your username or e-mail; if it is registered you will get a link to set a new password.'}</p>
        {!isConfigured && <Notice kind="error">{t('notConfigured')}</Notice>}
        {error && <Notice kind="error">{error}</Notice>}
        {sent ? (
          <>
            <Notice kind="success">{ar
              ? 'لو البيانات صح، اتبعت رابط على الإيميل. افتحه من نفس الجهاز وغيّر كلمة السر.'
              : 'If the details are right, a link was sent. Open it on the same device and set a new password.'}</Notice>
            <p className="muted small">{ar
              ? 'ملاحظة: لحد ما يتم ظبط SMTP في Supabase، الإيميلات مش هتوصل.'
              : 'Note: until SMTP is configured in Supabase, the e-mails will not arrive.'}</p>
          </>
        ) : (
          <form onSubmit={submit}>
            <Field label={ar ? 'اسم المستخدم أو الإيميل' : 'Username or e-mail'} value={who}
                   onChange={(e) => setWho(e.target.value)} autoComplete="username" autoFocus />
            <button className="btn btn--primary" disabled={busy || !isConfigured}>{busy ? '…' : (ar ? 'ابعت الرابط' : 'Send the link')}</button>
          </form>
        )}
        <p className="small"><Link to="/">← {ar ? 'رجوع لتسجيل الدخول' : 'Back to sign in'}</Link></p>
      </div>
    </div>
  );
}
