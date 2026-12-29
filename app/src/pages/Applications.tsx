import { useState } from 'react';
import { Link } from 'react-router-dom';
import { useAsk } from '../components/prompt';
import { useLoad } from '../lib/data';
import { supabase, callRule } from '../lib/supabase';
import { Notice, Spinner, Chip } from '../components/ui';
import { useL } from './counselling/common';
import { ServiceTabs } from './service/common';
import { CounsellingTabs } from './counselling/common';

type Queue = 'service' | 'counselling' | 'manager';
type CourseApplication = {
  submission_id: number; received_at: string; processing_status: string; attempt_count: number;
  error_message: string | null; applicant_name: string | null; applicant_name_ar: string | null;
  applicant_name_en: string | null; applicant_mobile: string | null; applicant_email: string | null;
  participant_name: string | null; round_id: number | null; enrollment_id: number | null;
  content_name: string | null; round_number: number | null; form_choice_label: string | null;
  answers: Record<string, unknown> | null; handled_note: string | null; handled_by: string | null;
};
type CounsellingApplication = {
  submission_id: number; form_id: string; received_at: string; processing_status: string;
  applicant_name: string | null; applicant_name_ar: string | null; applicant_name_en: string | null;
  applicant_mobile: string | null; applicant_email: string | null; answers: Record<string, unknown> | null;
  handled_note: string | null; handled_by: string | null;
};

const statusTone: Record<string, 'amber' | 'green' | 'red' | 'grey'> = {
  Pending: 'amber', Processed: 'green', Failed: 'red', Dismissed: 'grey',
};

export function Applications({ queue }: { queue: Queue }) {
  const { L, ar, f } = useL();
  const [busyId, setBusyId] = useState<number | null>(null);
  const [message, setMessage] = useState<{ kind: 'success' | 'error'; text: string } | null>(null);
  const { data, loading, error, reload } = useLoad(async () => {
    const [courses, counselling] = await Promise.all([
      queue === 'counselling' ? Promise.resolve({ data: [], error: null }) :
        supabase.from('public_course_submissions').select('*').order('received_at', { ascending: false }).limit(500),
      queue === 'service' ? Promise.resolve({ data: [], error: null }) :
        supabase.from('counselling_submissions').select('*').order('received_at', { ascending: false }).limit(500),
    ]);
    return {
      courses: (courses.data as CourseApplication[] | null) ?? [],
      counselling: (counselling.data as CounsellingApplication[] | null) ?? [],
      err: courses.error?.message ?? counselling.error?.message ?? '',
    };
  }, [queue]);

  const ask = useAsk();
  const title = queue === 'service' ? L('طلبات الكورسات', 'Course applications')
    : queue === 'counselling' ? L('طلبات المشورة', 'Counselling requests')
      : L('طلبات الموقع العام', 'Public site applications');

  async function decideCounselling(row: CounsellingApplication, decision: 'Processed' | 'Dismissed') {
    const note = decision === 'Dismissed'
      ? await ask({ title: L('سبب رفض الطلب', 'Reason for declining the request'), label: L('السبب', 'Reason'), multiline: true })
      : null;
    if (decision === 'Dismissed' && note == null) return;
    setBusyId(row.submission_id); setMessage(null);
    const result = await callRule('cns_intake_decide', { p_submission_id: row.submission_id, p_decision: decision, p_note: note });
    setBusyId(null);
    setMessage(result.ok
      ? { kind: 'success', text: String(result.msg ?? L('اتحفظ القرار.', 'Decision saved.')) }
      : { kind: 'error', text: String(result.msg ?? result.code ?? L('حصل خطأ.', 'Something went wrong.')) });
    if (result.ok) await reload();
  }

  async function retryCourse(row: CourseApplication) {
    setBusyId(row.submission_id); setMessage(null);
    const result = await callRule('course_submission_retry', { p_submission_id: row.submission_id, p_round_id: row.round_id });
    setBusyId(null);
    setMessage(result.ok
      ? { kind: 'success', text: String(result.msg ?? L('اتعملت إعادة المحاولة.', 'Application retried.')) }
      : { kind: 'error', text: String(result.msg ?? result.code ?? L('حصل خطأ.', 'Something went wrong.')) });
    await reload();
  }

  async function dismissCourse(row: CourseApplication) {
    const note = await ask({ title: L('سبب إغلاق الطلب', 'Reason for closing the application'), label: L('السبب', 'Reason'), multiline: true });
    if (note == null) return;
    setBusyId(row.submission_id); setMessage(null);
    const result = await callRule('course_submission_dismiss', { p_submission_id: row.submission_id, p_note: note });
    setBusyId(null);
    setMessage(result.ok
      ? { kind: 'success', text: String(result.msg ?? L('اتقفل الطلب.', 'Application closed.')) }
      : { kind: 'error', text: String(result.msg ?? result.code ?? L('حصل خطأ.', 'Something went wrong.')) });
    if (result.ok) await reload();
  }

  const renderAnswers = (answers: Record<string, unknown> | null) => {
    if (!answers) return null;
    const entries = Object.entries(answers).filter(([, v]) => v !== null && v !== '');
    if (!entries.length) return null;
    return <dl className="application__answers">{entries.map(([key, value]) => (
      <div key={key}><dt>{key.replace(/[_-]/g, ' ')}</dt><dd>{typeof value === 'object' ? JSON.stringify(value) : String(value)}</dd></div>
    ))}</dl>;
  };

  return <>
    {queue === 'service' && <ServiceTabs />}
    {queue === 'counselling' && <CounsellingTabs />}
    <header className="page__head page__head--row page__head--line">
      <div><h1 className="h1">{title}</h1><p className="muted">{L('طلبات الموقع بتظهر هنا عشان الإدارة تراجعها وتتابعها.', 'Requests from the public site appear here for staff review and follow-up.')}</p></div>
      {queue === 'manager' && <Link className="btn btn--ghost" to="/managers/dashboard/combined">{L('اللوحة المجمعة', 'Combined dashboard')}</Link>}
    </header>
    {(error || data?.err) && <Notice kind="error">{error || data?.err}</Notice>}
    {message && <Notice kind={message.kind}>{message.text}</Notice>}
    {!data || loading ? <Spinner /> : (
      <div className="applications">
        {queue !== 'counselling' && <section>
          <h2 className="h2">{L('تقديمات الكورسات', 'Course applications')} <span className="muted">({f.number(data.courses.length)})</span></h2>
          {data.courses.length === 0 ? <div className="card empty">{L('مفيش طلبات كورسات.', 'No course applications.')}</div> : data.courses.map((row) => (
            <article className="card application" key={`course-${row.submission_id}`}>
              <div className="application__head">
                <div><h3 className="h3">{row.applicant_name_ar || row.applicant_name_en || row.applicant_name || L('اسم غير متاح', 'Name unavailable')}</h3>
                  <p className="muted small">{f.dateTime(row.received_at)} · {row.applicant_mobile || '—'} · {row.applicant_email || '—'}</p></div>
                <Chip tone={statusTone[row.processing_status] ?? 'grey'}>{row.processing_status}</Chip>
              </div>
              <p><b>{row.content_name ?? L('كورس غير محدد', 'Course unavailable')}</b>{row.round_number != null ? ` · ${L('راوند', 'Round')} ${row.round_number}` : ''}</p>
              {row.participant_name && <p>{L('المشارك', 'Participant')}: {row.participant_name}</p>}
              {row.enrollment_id != null && <p className="muted small">{L('رقم التسجيل', 'Enrollment')}: {row.enrollment_id}</p>}
              {row.error_message && <Notice kind="error">{row.error_message}</Notice>}
              {row.handled_note && <p className="muted small">{L('ملاحظة', 'Note')}: {row.handled_note}</p>}
              {renderAnswers(row.answers)}
              {row.processing_status !== 'Processed' && row.processing_status !== 'Dismissed' && <div className="row application__actions">
                <button className="btn btn--primary btn--small" disabled={busyId === row.submission_id} onClick={() => void retryCourse(row)}>{L('راجع التسجيل', 'Retry application')}</button>
                <button className="btn btn--ghost btn--small" disabled={busyId === row.submission_id} onClick={() => void dismissCourse(row)}>{L('إغلاق الطلب', 'Close application')}</button>
              </div>}
            </article>
          ))}
        </section>}
        {queue !== 'service' && <section>
          <h2 className="h2">{L('طلبات المشورة والمشيرين', 'Counselling and counsellor requests')} <span className="muted">({f.number(data.counselling.length)})</span></h2>
          {data.counselling.length === 0 ? <div className="card empty">{L('مفيش طلبات مشورة.', 'No counselling requests.')}</div> : data.counselling.map((row) => {
            const isSession = row.form_id === 'public_counselling_request';
            return <article className="card application" key={`cns-${row.submission_id}`}>
              <div className="application__head">
                <div><h3 className="h3">{isSession ? L('طلب جلسة', 'Session request') : L('تقديم مشير', 'Counsellor application')} · {row.applicant_name_ar || row.applicant_name_en || row.applicant_name || '—'}</h3>
                  <p className="muted small">{f.dateTime(row.received_at)} · {row.applicant_mobile || '—'} · {row.applicant_email || '—'}</p></div>
                <Chip tone={statusTone[row.processing_status] ?? 'grey'}>{row.processing_status}</Chip>
              </div>
              {renderAnswers(row.answers)}
              {row.handled_note && <p className="muted small">{L('ملاحظة', 'Note')}: {row.handled_note}</p>}
              {row.processing_status === 'Pending' && <div className="row application__actions">
                <button className="btn btn--primary btn--small" disabled={busyId === row.submission_id} onClick={() => void decideCounselling(row, 'Processed')}>{isSession ? L('تم التواصل / متابعة', 'Follow-up recorded') : L('مراجعة التقديم', 'Mark reviewed')}</button>
                <button className="btn btn--ghost btn--small" disabled={busyId === row.submission_id} onClick={() => void decideCounselling(row, 'Dismissed')}>{L('رفض الطلب', 'Decline request')}</button>
              </div>}
            </article>;
          })}
        </section>}
      </div>
    )}
  </>;
}
