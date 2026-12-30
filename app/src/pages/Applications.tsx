import { useState } from 'react';
import { Link } from 'react-router-dom';
import { useAsk } from '../components/prompt';
import { rows, useLoad } from '../lib/data';
import { supabase, callRule } from '../lib/supabase';
import { Avatar, Chip, Drawer, Notice, Spinner } from '../components/ui';
import { useL } from './counselling/common';
import { ServiceTabs } from './service/common';
import { CounsellingTabs } from './counselling/common';
import { EnrollmentPanel } from './service/EnrollmentPanel';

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
/** What the requests table needs from the enrollment a site request created. */
type RequestBalance = {
  enrollment_id: number; person_id: number; round_id: number; status_id: number; enrollment_status: string;
  round_number: number; content_name: string;
};
/** One line of the requests table, whichever line of the centre it belongs to. */
type RequestRow = { key: string; name: string; pill: string; date: string; action: string; open: () => void };

const statusTone: Record<string, 'amber' | 'green' | 'red' | 'grey'> = {
  Pending: 'amber', Processed: 'green', Failed: 'red', Dismissed: 'grey',
};

/** How many rows a requests list shows before «آخرين». */
const FIRST_ROWS = 8;

export function Applications({ queue }: { queue: Queue }) {
  const { L, f } = useL();
  const [busyId, setBusyId] = useState<number | null>(null);
  const [message, setMessage] = useState<{ kind: 'success' | 'error'; text: string } | null>(null);
  const [openEnrollment, setOpenEnrollment] = useState<number | null>(null);
  const [openRequest, setOpenRequest] = useState<CourseApplication | null>(null);
  const [openCounselling, setOpenCounselling] = useState<CounsellingApplication | null>(null);
  const { data, loading, error, reload } = useLoad(async () => {
    const [courses, counselling] = await Promise.all([
      queue === 'counselling' ? Promise.resolve({ data: [], error: null }) :
        supabase.from('public_course_submissions').select('*').order('received_at', { ascending: false }).limit(500),
      queue === 'service' ? Promise.resolve({ data: [], error: null }) :
        supabase.from('counselling_submissions').select('*').order('received_at', { ascending: false }).limit(500),
    ]);
    const list = (courses.data as CourseApplication[] | null) ?? [];
    // the status of the enrollment each course request created (a site request makes one)
    const ids = list.map((r) => r.enrollment_id).filter((x): x is number => x != null);
    let balances: RequestBalance[] = [];
    if (ids.length) {
      balances = rows<RequestBalance[]>(await supabase.from('enrollment_balances')
        .select('enrollment_id, person_id, round_id, status_id, enrollment_status, round_number, content_name')
        .in('enrollment_id', ids));
    }
    return {
      courses: list,
      counselling: (counselling.data as CounsellingApplication[] | null) ?? [],
      balances,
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
    if (result.ok) setOpenCounselling(null);
    await reload();
  }

  async function retryCourse(row: CourseApplication) {
    setBusyId(row.submission_id); setMessage(null);
    const result = await callRule('course_submission_retry', { p_submission_id: row.submission_id, p_round_id: row.round_id });
    setBusyId(null);
    setMessage(result.ok
      ? { kind: 'success', text: String(result.msg ?? L('اتعملت إعادة المحاولة.', 'Application retried.')) }
      : { kind: 'error', text: String(result.msg ?? result.code ?? L('حصل خطأ.', 'Something went wrong.')) });
    if (result.ok) setOpenRequest(null);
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
    if (result.ok) setOpenRequest(null);
    await reload();
  }

  const renderAnswers = (answers: Record<string, unknown> | null) => {
    if (!answers) return null;
    const entries = Object.entries(answers).filter(([, v]) => v !== null && v !== '');
    if (!entries.length) return null;
    return <dl className="application__answers">{entries.map(([key, value]) => (
      <div key={key}><dt>{key.replace(/[_-]/g, ' ')}</dt><dd>{typeof value === 'object' ? JSON.stringify(value) : String(value)}</dd></div>
    ))}</dl>;
  };

  /* ---------- the requests that came from the site and are not handled yet ---------- */
  const balanceOf = new Map((data?.balances ?? []).map((b) => [b.enrollment_id, b]));
  const applicantOf = (row: { applicant_name: string | null; applicant_name_ar: string | null; applicant_name_en: string | null }) =>
    row.applicant_name_ar || row.applicant_name_en || row.applicant_name || L('اسم غير متاح', 'Name unavailable');

  // a course request stays until its enrollment is confirmed: Applied = 1. A request that failed to
  // process has no enrollment yet and stays too (nothing is handled until someone retries or closes it).
  const courseRows: RequestRow[] = (data?.courses ?? [])
    .filter((row) => {
      if (row.processing_status === 'Dismissed') return false;
      const b = row.enrollment_id != null ? balanceOf.get(row.enrollment_id) : null;
      return b ? b.status_id === 1 : true;
    })
    .map((row) => {
      const b = row.enrollment_id != null ? balanceOf.get(row.enrollment_id) : undefined;
      const course = b?.content_name ?? row.content_name ?? L('كورس غير محدد', 'Course unavailable');
      const group = b?.round_number ?? row.round_number;
      return {
        key: `course-${row.submission_id}`,
        name: applicantOf(row),
        pill: group != null ? `${course} – ${L('المجموعة', 'Group')} ${f.number(group)}` : course,
        date: f.date(row.received_at),
        action: b ? L('تأكيد الطلب', 'Confirm request') : L('مراجعة الطلب', 'Review request'),
        open: () => (b ? setOpenEnrollment(b.enrollment_id) : setOpenRequest(row)),
      };
    });

  // a counselling request stays until someone records the follow-up or declines it
  const counsellingRows: RequestRow[] = (data?.counselling ?? [])
    .filter((row) => row.processing_status !== 'Processed' && row.processing_status !== 'Dismissed')
    .map((row) => ({
      key: `cns-${row.submission_id}`,
      name: applicantOf(row),
      pill: row.form_id === 'public_counselling_request' ? L('طلب جلسة مشورة', 'Counselling session request') : L('تقديم مشير', 'Counsellor application'),
      date: f.date(row.received_at),
      action: L('مراجعة الطلب', 'Review request'),
      open: () => setOpenCounselling(row),
    }));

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
        {queue !== 'counselling' && (
          <RequestsCard L={L} f={f}
                        title={queue === 'manager' ? L('طلبات الكورسات', 'Course requests') : L('طلبات جديدة', 'New requests')}
                        pillHeader={L('الدورة والمجموعة', 'Course and group')}
                        hint={L('سجلوا ولم يتم التأكيد بعد. اضغط على الطلب لتأكيده.', 'Registered and not confirmed yet. Open a request to confirm it.')}
                        empty={L('مفيش طلبات جديدة دلوقتي.', 'No new requests right now.')}
                        rows={courseRows} />
        )}
        {queue !== 'service' && (
          <RequestsCard L={L} f={f}
                        title={queue === 'manager' ? L('طلبات المشورة والمشيرين', 'Counselling and counsellor requests') : L('طلبات جديدة', 'New requests')}
                        pillHeader={L('نوع الطلب', 'Request type')}
                        hint={L('طلبات جاية من الموقع ومستنية المتابعة. اضغط على الطلب لمراجعته.', 'Requests from the site waiting for follow-up. Open one to review it.')}
                        empty={L('مفيش طلبات مشورة جديدة.', 'No new counselling requests.')}
                        rows={counsellingRows} />
        )}
      </div>
    )}

    {/* the request drawer: the enrollment that a course request created, with its money and its actions */}
    {openEnrollment != null && <EnrollmentPanel enrollmentId={openEnrollment} onClose={() => setOpenEnrollment(null)}
                                                  onChanged={() => void reload()} />}

    {/* a course request that never became an enrollment: retry or close it */}
    {openRequest && <Drawer title={applicantOf(openRequest)}
                            subtitle={[openRequest.content_name ?? L('كورس غير محدد', 'Course unavailable'),
                              openRequest.round_number != null ? `${L('المجموعة', 'Group')} ${f.number(openRequest.round_number)}` : null,
                              openRequest.form_choice_label].filter(Boolean).join(' · ')}
                            onClose={() => setOpenRequest(null)} wide>
      <div className="row spread enr-status">
        <div className="row"><Chip tone={statusTone[openRequest.processing_status] ?? 'grey'}>{openRequest.processing_status}</Chip></div>
        <span className="muted small">{L('سجل في', 'Registered')} {f.dateTime(openRequest.received_at)}</span>
      </div>
      <div className="phone-line">
        <span className="muted">{L('الموبيل', 'Mobile')}:</span>
        <bdi className="phone-line__num" dir="ltr">{openRequest.applicant_mobile || '—'}</bdi>
      </div>
      {openRequest.error_message && <Notice kind="error">{openRequest.error_message}</Notice>}
      {openRequest.handled_note && <p className="muted small">{L('ملاحظة', 'Note')}: {openRequest.handled_note}</p>}
      {renderAnswers(openRequest.answers)}
      <div className="enr-actions">
        <div className="enr-main">
          <button className="btn btn--primary" disabled={busyId === openRequest.submission_id}
                  onClick={() => void retryCourse(openRequest)}>{L('راجع التسجيل', 'Retry application')}</button>
          <button className="btn btn--ghost" disabled={busyId === openRequest.submission_id}
                  onClick={() => void dismissCourse(openRequest)}>{L('إغلاق الطلب', 'Close application')}</button>
        </div>
      </div>
    </Drawer>}

    {/* a counselling request: the same drawer shape, with the follow-up and the decline */}
    {openCounselling && <Drawer title={applicantOf(openCounselling)}
                                subtitle={[openCounselling.form_id === 'public_counselling_request' ? L('طلب جلسة مشورة', 'Counselling session request') : L('تقديم مشير', 'Counsellor application')].join(' · ')}
                                onClose={() => setOpenCounselling(null)} wide>
      <div className="row spread enr-status">
        <div className="row"><Chip tone={statusTone[openCounselling.processing_status] ?? 'grey'}>{openCounselling.processing_status}</Chip></div>
        <span className="muted small">{L('سجل في', 'Registered')} {f.dateTime(openCounselling.received_at)}</span>
      </div>
      <div className="phone-line">
        <span className="muted">{L('الموبيل', 'Mobile')}:</span>
        <bdi className="phone-line__num" dir="ltr">{openCounselling.applicant_mobile || '—'}</bdi>
      </div>
      {openCounselling.handled_note && <p className="muted small">{L('ملاحظة', 'Note')}: {openCounselling.handled_note}</p>}
      {renderAnswers(openCounselling.answers)}
      <div className="enr-actions">
        <div className="enr-main">
          <button className="btn btn--primary" disabled={busyId === openCounselling.submission_id}
                  onClick={() => void decideCounselling(openCounselling, 'Processed')}>
            {openCounselling.form_id === 'public_counselling_request' ? L('تم التواصل / متابعة', 'Follow-up recorded') : L('مراجعة التقديم', 'Mark reviewed')}
          </button>
          <button className="btn btn--danger-ghost" disabled={busyId === openCounselling.submission_id}
                  onClick={() => void decideCounselling(openCounselling, 'Dismissed')}>{L('رفض الطلب', 'Decline request')}</button>
        </div>
      </div>
    </Drawer>}
  </>;
}

/** One card of requests: the count and the «آخرين» control in the header, then the table he drew.
 *  Every staff account sees this same card for the line it is allowed to open. */
function RequestsCard({ title, hint, empty, pillHeader, rows: list, L, f }:
  { title: string; hint: string; empty: string; pillHeader: string; rows: RequestRow[]; L: (ar: string, en: string) => string; f: ReturnType<typeof useL>['f'] }) {
  const [showAll, setShowAll] = useState(false);
  const shown = showAll ? list : list.slice(0, FIRST_ROWS);
  const hidden = list.length - shown.length;
  return (
    <section className="req">
      <header className="req__head">
        <div>
          <h2 className="req__title">{title}<span className="req__count">{f.number(list.length)}</span></h2>
          <p className="req__hint">{hint}</p>
        </div>
        {hidden > 0 && (
          <button type="button" className="btn btn--ghost btn--small" onClick={() => setShowAll(true)}>
            {L(`+ ${f.number(hidden)} آخرين`, `+ ${f.number(hidden)} more`)}
          </button>
        )}
      </header>
      {list.length === 0 ? <p className="req__empty">{empty}</p> : (
        <div className="table-wrap">
          <table className="table req__table">
            <thead><tr>
              <th>{L('المتقدم', 'Applicant')}</th>
              <th>{pillHeader}</th>
              <th>{L('تاريخ التسجيل', 'Registered')}</th>
              <th>{L('الإجراء', 'Action')}</th>
            </tr></thead>
            <tbody>
              {shown.map((row) => (
                <tr key={row.key} className="table__link" onClick={row.open}>
                  <td><span className="who"><Avatar name={row.name} /><strong>{row.name}</strong></span></td>
                  <td><span className="req__pill">{row.pill}</span></td>
                  <td className="muted nowrap">{row.date}</td>
                  <td>
                    <button type="button" className="btn btn--primary btn--small req__go"
                            onClick={(ev) => { ev.stopPropagation(); row.open(); }}>← {row.action}</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
