import { useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Chip, Notice, SearchSelect, Spinner } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { PrintHead, printPage, useDrawerPrint } from '../../components/print';
import { answerNotice, callCns, dependentsList, historyRefusal, useL, STATUS, type CnsSession, type Msg } from './common';

type Phone = { id: string; phone: string; owner: string; is_primary: boolean };
type Violation = { violation_id: string; kind: string; occurred_at: string; ban_until: string | null; waived_at: string | null; is_active: boolean };

/** One beneficiary's whole file: details, phones, sessions, money, violations, merge and archive. */
export function BeneficiaryDetail({ beneficiaryId, onClose, onChanged }:
  { beneficiaryId: string; onClose: () => void; onChanged: (m: Msg) => void }) {
  useDrawerPrint();
  const { L, ar, f } = useL();
  const ask = useAsk();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [edit, setEdit] = useState({ full_name: '', age: '', is_married: '', guardian: '', notes: '' });
  const [phone, setPhone] = useState({ phone: '', owner: 'self', primary: false });
  const [mergeInto, setMergeInto] = useState('');
  const [loaded, setLoaded] = useState(false);
  // the counts the safe delete refused on: the force path is only offered after that refusal
  const [refused, setRefused] = useState<Record<string, unknown> | null>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    const [me, phones, sessions, violations, money, perms, others] = await Promise.all([
      supabase.from('cns_beneficiaries').select('*').eq('beneficiary_id', beneficiaryId).single(),
      supabase.from('cns_beneficiary_phones').select('*').eq('beneficiary_id', beneficiaryId).order('is_primary', { ascending: false }),
      supabase.from('cns_sessions').select('*').eq('beneficiary_id', beneficiaryId).order('starts_at', { ascending: false }).limit(100),
      supabase.from('cns_beneficiary_violations').select('*').eq('beneficiary_id', beneficiaryId).order('occurred_at', { ascending: false }),
      callCns('cns_beneficiary_summary', { p_beneficiary_id: beneficiaryId }),
      supabase.from('cns_my_permissions').select('*').single(),
      supabase.from('cns_beneficiaries').select('beneficiary_id,person_code,full_name,phone').neq('beneficiary_id', beneficiaryId).order('full_name').limit(1000),
    ]);
    return {
      me: me.data as { beneficiary_id: string; full_name: string; person_code: string | null; age: number | null; is_married: boolean | null;
        guardian_name: string | null; notes: string | null; is_active: boolean; archived_at: string | null; is_banned: boolean;
        sessions_total: number; sessions_attended: number; outstanding: number; phone: string | null } | null,
      phones: (phones.data as Phone[]) ?? [],
      sessions: (sessions.data as CnsSession[]) ?? [],
      violations: (violations.data as Violation[]) ?? [],
      money,
      perms: perms.data as { can_archive_beneficiaries: boolean } | null,
      others: (others.data as { beneficiary_id: string; full_name: string; person_code: string | null; phone: string | null }[]) ?? [],
      loadError: me.error?.message ?? '',
    };
  }, [beneficiaryId]);

  if (data && !loaded && data.me) {
    setLoaded(true);
    setEdit({
      full_name: data.me.full_name ?? '', age: data.me.age == null ? '' : String(data.me.age),
      is_married: data.me.is_married == null ? '' : String(data.me.is_married),
      guardian: data.me.guardian_name ?? '', notes: data.me.notes ?? '',
    });
  }

  const run = async (name: string, args: Record<string, unknown>) => {
    setBusy(true);
    const r = await callCns(name, args);
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { await reload(); onChanged(n); }
    return r;
  };

  /* الحذف النهائي: مش بيرجع، فبيتأكد بالاسم مكتوب. المركز نفسه بيرفض لو عليه جلسات أو فلوس أو مخالفات،
     وبيرجّع الأرقام عشان الشاشة تقول اللي متعلق بيه بالظبط. */
  const remove = async () => {
    const name = data?.me?.full_name ?? '';
    const typed = await ask({
      title: L('حذف المستفيد نهائي', 'Delete the beneficiary for good'),
      label: L('اكتب اسم المستفيد زي ما هو مكتوب', 'Type the beneficiary name exactly'),
      hint: L('الحذف مش بيرجع تاني. لو عليه جلسات أو فلوس أو مخالفات، المركز هيرفض ويقولك عليه إيه.',
              'This cannot be undone. If the record has sessions, money or violations, it is refused and you are told what is attached.'),
      placeholder: name,
      required: true,
      confirm: L('احذف نهائي', 'Delete for good'),
    });
    if (typed == null) return;
    if (typed.trim() !== name.trim()) {
      setMsg({ kind: 'error', text: L('الاسم مش مطابق، مفيش حذف.', 'The name does not match, so nothing was deleted.') });
      return;
    }
    setBusy(true);
    const r = await callCns('cns_beneficiary_delete', { p_beneficiary_id: beneficiaryId });
    setBusy(false);
    if (r.ok) {
      onChanged({ kind: 'success', text: L('المستفيد اتحذف نهائي.', 'The beneficiary was deleted for good.') });
      onClose();
      return;
    }
    if (r.code === 'HAS_HISTORY') { setRefused(r); setMsg({ kind: 'error', text: historyRefusal(r, ar, f.money) }); return; }
    setMsg({ kind: 'error', text: answerNotice(r, ar).text });
  };

  /* The force path: offered only after the safe delete refuses. Two confirmations - the name typed,
     then the word, in a question that says exactly what is going. */
  const forceRemove = async () => {
    const name = data?.me?.full_name ?? '';
    const typed = await ask({
      title: L('حذف قسري — كل حاجة هتتشال', 'Force delete - everything goes'),
      label: L('اكتب اسم المستفيد زي ما هو مكتوب', 'Type the beneficiary name exactly'),
      hint: L('ده مش الحذف العادي: بيمسح الجلسات والفلوس والمخالفات كمان.', 'This is not the usual delete: sessions, money and violations go too.'),
      placeholder: name, required: true, confirm: L('التالي', 'Next'),
    });
    if (typed == null) return;
    if (typed.trim() !== name.trim()) {
      setMsg({ kind: 'error', text: L('الاسم مش مطابق، مفيش حذف.', 'The name does not match, so nothing was deleted.') });
      return;
    }
    const word = await ask({
      title: L('هيتشال معاه: ' + dependentsList(refused ?? {}, ar, f.money) + '. اكتب «احذف» عشان تأكد.',
               'It destroys: ' + dependentsList(refused ?? {}, ar, f.money) + '. Type DELETE to confirm.'),
      label: L('اكتب الكلمة', 'Type the word'),
      hint: L('مش بيرجع. مفيش تراجع بعد دي.', 'It cannot be undone. There is no way back after this.'),
      required: true, confirm: L('احذف قسري نهائي', 'Delete for good'),
    });
    if (word == null) return;
    if (word.trim() !== (ar ? 'احذف' : 'DELETE')) {
      setMsg({ kind: 'error', text: L('الكلمة مش مطابقة، مفيش حذف.', 'The word does not match, so nothing was deleted.') });
      return;
    }
    setBusy(true);
    const r = await callCns('cns_beneficiary_force_delete', { p_beneficiary_id: beneficiaryId, p_confirm_name: name });
    setBusy(false);
    if (r.ok) {
      onChanged({ kind: 'success', text: L('المستفيد اتحذف، ومعاه كل اللي كان متعلق بيه.', 'The beneficiary and everything attached were deleted.') });
      onClose();
      return;
    }
    setMsg({ kind: 'error', text: answerNotice(r, ar).text });
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel drawer__panel--wide">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{data?.me?.full_name ?? L('ملف المستفيد', 'Beneficiary file')}</h2>
            <div className="muted small">{data?.me?.person_code ?? ''} {data?.me?.is_banned ? L('— موقوف', '— banned') : ''}</div></div>
          <span className="row" style={{ gap: 6 }}>
            <button className="btn btn--ghost btn--small no-print" onClick={printPage}>{L('طباعة', 'Print')}</button>
            <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
          </span>
        </header>
        <div className="drawer__body">
          <PrintHead title={L('ملف المستفيد', 'Beneficiary file')} subtitle={data?.me?.full_name ?? ''} />
          {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          {loading && !data ? <Spinner /> : !data?.me ? <Notice kind="error">{L('المستفيد مش موجود.', 'Beneficiary not found.')}</Notice> : (
            <>
              <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
                <Chip tone="blue">{L('جلسات', 'Sessions')}: {f.number(data.me.sessions_total)}</Chip>
                <Chip tone="green">{L('حضر', 'Attended')}: {f.number(data.me.sessions_attended)}</Chip>
                <Chip tone={Number(data.me.outstanding) > 0 ? 'red' : 'neutral'}>{L('متأخرات', 'Outstanding')}: {f.money(data.me.outstanding)}</Chip>
                {data.me.archived_at && <Chip tone="grey">{L('مؤرشف', 'Archived')}</Chip>}
              </div>

              <h3 className="h3">{L('البيانات', 'The details')}</h3>
              <div className="grid2">
                <label className="field"><span className="field__label">{L('الاسم', 'Name')}</span>
                  <input className="field__input" value={edit.full_name} onChange={(e) => setEdit({ ...edit, full_name: e.target.value })} /></label>
                <label className="field"><span className="field__label">{L('السن', 'Age')}</span>
                  <input className="field__input" inputMode="numeric" value={edit.age} onChange={(e) => setEdit({ ...edit, age: e.target.value })} /></label>
                <label className="field"><span className="field__label">{L('الحالة الاجتماعية', 'Marital status')}</span>
                  <select className="field__input field__select" value={edit.is_married} onChange={(e) => setEdit({ ...edit, is_married: e.target.value })}>
                    <option value="">{L('غير معروف', 'Unknown')}</option>
                    <option value="true">{L('متزوج', 'Married')}</option>
                    <option value="false">{L('أعزب', 'Single')}</option>
                  </select></label>
                <label className="field"><span className="field__label">{L('ولي الأمر', 'Guardian')}</span>
                  <input className="field__input" value={edit.guardian} onChange={(e) => setEdit({ ...edit, guardian: e.target.value })} /></label>
              </div>
              <label className="field"><span className="field__label">{L('ملاحظات', 'Notes')}</span>
                <textarea className="field__input field__textarea" rows={2} value={edit.notes} onChange={(e) => setEdit({ ...edit, notes: e.target.value })} /></label>
              <div className="row" style={{ justifyContent: 'flex-end' }}>
                <button className="btn btn--primary btn--small" disabled={busy}
                        onClick={() => run('cns_beneficiary_update', {
                          p_beneficiary_id: beneficiaryId, p_full_name: edit.full_name || null,
                          p_age: edit.age ? Number(edit.age) : null,
                          p_is_married: edit.is_married === '' ? null : edit.is_married === 'true',
                          p_guardian: edit.guardian || null, p_notes: edit.notes || null,
                        })}>{L('حفظ البيانات', 'Save')}</button>
              </div>

              <h3 className="h3">{L('الموبايلات', 'Phones')}</h3>
              <table className="table">
                <thead><tr><th>{L('الموبايل', 'Phone')}</th><th>{L('صاحب الرقم', 'Owner')}</th><th>{L('أساسي', 'Primary')}</th></tr></thead>
                <tbody>
                  {data.phones.length === 0 ? <tr><td colSpan={3} className="muted">{L('مفيش موبايلات مسجلة', 'No phones')}</td></tr>
                    : data.phones.map((p) => (
                      <tr key={p.id}><td><bdi className="mono">{p.phone}</bdi></td>
                        <td>{p.owner === 'guardian' ? L('ولي أمر', 'Guardian') : L('صاحب الملف', 'The beneficiary')}</td>
                        <td>{p.is_primary ? <Chip tone="green">{L('أساسي', 'Primary')}</Chip> : '—'}</td></tr>
                    ))}
                </tbody>
              </table>
              <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <label className="field" style={{ maxWidth: 190 }}><span className="field__label">{L('رقم جديد', 'New phone')}</span>
                  <input className="field__input" value={phone.phone} onChange={(e) => setPhone({ ...phone, phone: e.target.value })} /></label>
                <label className="field" style={{ maxWidth: 170 }}><span className="field__label">{L('صاحب الرقم', 'Owner')}</span>
                  <select className="field__input field__select" value={phone.owner} onChange={(e) => setPhone({ ...phone, owner: e.target.value })}>
                    <option value="self">{L('صاحب الملف', 'The beneficiary')}</option>
                    <option value="guardian">{L('ولي أمر', 'Guardian')}</option>
                  </select></label>
                <label className="row small" style={{ gap: 6 }}><input type="checkbox" checked={phone.primary}
                  onChange={(e) => setPhone({ ...phone, primary: e.target.checked })} />{L('أساسي', 'Primary')}</label>
                <button className="btn btn--ghost btn--small" disabled={busy || !phone.phone}
                        onClick={async () => { await run('cns_phone_add', { p_beneficiary_id: beneficiaryId, p_phone: phone.phone, p_owner: phone.owner, p_is_primary: phone.primary }); setPhone({ phone: '', owner: 'self', primary: false }); }}>
                  {L('أضف الرقم', 'Add')}</button>
              </div>

              <h3 className="h3">{L('الجلسات', 'Sessions')}</h3>
              {data.sessions.length === 0 ? <p className="muted small">{L('مفيش جلسات.', 'No sessions.')}</p> : (
                <table className="table">
                  <thead><tr><th>{L('الوقت', 'When')}</th><th>{L('المشير', 'Counsellor')}</th><th>{L('الحالة', 'Status')}</th><th>{L('المطلوب', 'Due')}</th><th>{L('المدفوع', 'Paid')}</th></tr></thead>
                  <tbody>
                    {data.sessions.slice(0, 30).map((s) => {
                      const st = STATUS[s.status] ?? { ar: s.status, en: s.status, tone: 'grey' };
                      return (
                        <tr key={s.booking_id}><td><bdi className="mono">{f.dateTime(s.starts_at)}</bdi></td>
                          <td>{s.therapist_name}</td><td><Chip tone={st.tone as never}>{ar ? st.ar : st.en}</Chip></td>
                          <td>{s.amount_due == null ? '—' : f.money(s.amount_due)}</td><td>{f.money(s.paid)}</td></tr>
                      );
                    })}
                  </tbody>
                </table>
              )}

              <h3 className="h3">{L('المخالفات', 'Violations')}</h3>
              {data.violations.length === 0 ? <p className="muted small">{L('مفيش مخالفات.', 'No violations.')}</p> : (
                <table className="table">
                  <thead><tr><th>{L('النوع', 'Kind')}</th><th>{L('التاريخ', 'When')}</th><th>{L('الإيقاف لحد', 'Banned until')}</th><th /></tr></thead>
                  <tbody>
                    {data.violations.map((v) => (
                      <tr key={v.violation_id}>
                        <td>{v.kind === 'late_cancel' ? L('إلغاء متأخر', 'Late cancel') : v.kind === 'no_show' ? L('عدم حضور', 'No-show') : v.kind}</td>
                        <td className="muted small">{f.dateTime(v.occurred_at)}</td>
                        <td>{v.waived_at ? <Chip tone="green">{L('ملغاة', 'Waived')}</Chip> : v.ban_until ? f.dateTime(v.ban_until) : '—'}</td>
                        <td className="row" style={{ justifyContent: 'flex-end' }}>
                          {!v.waived_at && <button className="btn btn--ghost btn--small" disabled={busy}
                            onClick={async () => { const reason = await ask({ title: L('سبب إلغاء المخالفة', 'Reason to waive'), label: L('السبب', 'Reason'), multiline: true }); if (reason != null) await run('cns_violation_waive_by_id', { p_violation_id: v.violation_id, p_reason: reason || 'عذر' }); }}>
                            {L('الغِ المخالفة', 'Waive')}</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}

              <h3 className="h3">{L('الملف والحساب', 'File and account')}</h3>
              <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <div style={{ minWidth: 260, flex: '1 1 260px' }}>
                  <SearchSelect label={L('دمج في مستفيد تاني (لو مكرر)', 'Merge into another beneficiary (duplicate)')}
                                value={mergeInto} onChange={setMergeInto}
                                placeholder={L('اكتب الاسم أو افتح القايمة', 'Type the name or open the list')}
                                options={data.others.map((b) => ({
                                  value: b.beneficiary_id, label: b.full_name,
                                  sub: [b.person_code, b.phone].filter(Boolean).join(' · '),
                                }))} />
                </div>
                <button className="btn btn--ghost btn--small" disabled={busy || !mergeInto}
                        onClick={async () => { const reason = await ask({ title: L('سبب الدمج', 'Reason for the merge'), label: L('السبب', 'Reason'), defaultValue: 'تكرار' }); if (reason != null) await run('cns_beneficiary_merge', { p_from: beneficiaryId, p_into: mergeInto, p_reason: reason }); }}>
                  {L('دمج', 'Merge')}</button>
                <button className="btn btn--ghost btn--small" disabled={busy || !data.perms?.can_archive_beneficiaries}
                        title={data.perms?.can_archive_beneficiaries ? '' : L('مش معاك صلاحية الأرشفة', 'No archive permission')}
                        onClick={() => run('cns_archive', { p_kind: 'beneficiary', p_id: beneficiaryId, p_archived: !data.me!.archived_at })}>
                  {data.me.archived_at ? L('استعادة من الأرشيف', 'Restore') : L('أرشفة', 'Archive')}</button>
              </div>
              {!data.perms?.can_archive_beneficiaries && <p className="muted small">{L('صلاحية الأرشفة بتتظبط من صلاحيات المستخدم في المركز.', 'The archive permission is set on the account in the centre.')}</p>}

              {/* الحذف النهائي تحت، لوحده — مش عايزين ضغطة غلط تمسح مستفيد */}
              <div className="row" style={{ gap: 8, alignItems: 'center', flexWrap: 'wrap', marginTop: 10 }}>
                <button className="btn btn--danger-ghost btn--small" disabled={busy || !data.perms?.can_archive_beneficiaries}
                        title={data.perms?.can_archive_beneficiaries ? L('حذف نهائي — مش بيرجع', 'Delete for good — cannot be undone')
                                                                   : L('مش معاك صلاحية الأرشفة', 'No archive permission')}
                        onClick={remove}>
                  {L('حذف نهائي', 'Delete for good')}</button>
                <span className="muted small">{L('الحذف النهائي مش بيرجع. لو المستفيد عليه جلسات أو فلوس أو مخالفات، المركز هيرفض ويقولك عليه إيه — استخدم الأرشفة.',
                                                     'A permanent delete cannot be undone. If the beneficiary has sessions, money or violations, it is refused and you are told what is attached — use Archive.')}</span>
              </div>
              {refused && (
                <div className="notice notice--error" style={{ marginTop: 10 }}>
                  <div><b>{L('حذف قسري', 'Force delete')}</b></div>
                  <p className="small" style={{ margin: '4px 0 8px' }}>
                    {L('لو لازم يتشال رغم إن عليه تاريخ، الحذف القسري بيمسح معاه: ',
                       'If it has to go even though it has history, a force delete destroys: ')}
                    {dependentsList(refused, ar, f.money)}
                    {L(' — ومش بيرجع.', ' — and it cannot be undone.')}
                  </p>
                  <button className="btn btn--danger btn--small" disabled={busy || !data.perms?.can_archive_beneficiaries}
                          onClick={forceRemove}>{L('حذف قسري نهائي', 'Force delete')}</button>
                </div>
              )}
            </>
          )}
        </div>
      </section>
    </div>
  );
}
