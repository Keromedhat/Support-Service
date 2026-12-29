import { useState, type FormEvent } from 'react';
import { useAuth } from '../lib/auth';
import { useI18n } from '../lib/i18n';
import { isConfigured } from '../lib/supabase';
import { Link } from 'react-router-dom';
import { Brand, Field, LanguageButton, Notice, PasswordField } from '../components/ui';

/**
 * The sign-in page of the centre's own app: a navy brand panel with the logo and the name on one
 * side, and the white card with the two fields on the other. On a phone the panel goes away and
 * only the card is shown.
 */
export function SignIn() {
  const { signIn } = useAuth();
  const { t, codeText } = useI18n();
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!username.trim() || !password) { setError(t('fillBoth')); return; }
    setBusy(true); setError('');
    const r = await signIn(username, password);
    setBusy(false);
    if (!r.ok) {
      setPassword('');
      setError(r.code === 'wrong_login' ? t('wrongLogin')
             : r.code === 'network' ? t('networkError')
             : r.code === 'not_configured' ? t('notConfigured')
             : codeText(r.code, r.msg));
    }
  }

  return (
    <div className="auth">
      <section className="auth__panel auth__panel--brand">
        <div className="auth__art" aria-hidden="true">
          <span className="auth__ring auth__ring--1" />
          <span className="auth__ring auth__ring--2" />
        </div>

        <div className="auth__lockup">
          <img src="/logo-sm.png" alt="" width={58} height={48} className="auth__mark" onError={(e) => { (e.currentTarget as HTMLImageElement).style.display = 'none'; }} />
          <div className="auth__lockup-text">
            <b>{t('appName')}</b>
            <small>{t('appTagline')}</small>
          </div>
        </div>

        <div className="auth__content">
          <img src="/logo-hero.png" alt="" className="auth__hero" onError={(e) => { (e.currentTarget as HTMLImageElement).style.display = 'none'; }} />
          <h2>{t('signInWelcome')}</h2>
          <p>{t('signInBrandLine')}</p>
        </div>

        <LanguageButton light />
      </section>

      <section className="auth__panel auth__panel--form">
        <div className="auth__top"><LanguageButton /></div>
        <form className="card auth__card" onSubmit={submit} noValidate>
          <div className="auth__mobile-brand"><Brand size={44} /></div>
          <p className="auth__overline">{t('signInOverline')}</p>
          <h1 className="h1">{t('signInTitle')}</h1>
          <p className="muted auth__who">{t('signInHint')}</p>
          {!isConfigured && <Notice kind="error">{t('notConfigured')}</Notice>}
          {error && <Notice kind="error">{error}</Notice>}
          <Field label={t('username')} value={username} onChange={(e) => setUsername(e.target.value)}
                 autoComplete="username" autoCapitalize="none" spellCheck={false} autoFocus dir="ltr" />
          <PasswordField label={t('password')} value={password} onChange={(e) => setPassword(e.target.value)}
                         autoComplete="current-password" dir="ltr" />
          <button className="btn btn--primary btn--block auth__submit" disabled={busy || !isConfigured}>
            {busy ? t('signingIn') : t('signIn')}
          </button>
          <p className="small center"><Link to="/forgot-password">{t('forgotPassword')}</Link></p>
        </form>
      </section>
    </div>
  );
}
