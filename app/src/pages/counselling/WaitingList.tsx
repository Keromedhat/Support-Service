import { useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Chip, Drawer, Empty, Notice, SearchSelect, SelectField, Spinner } from '../../components/ui';
import { answerNotice, callCns, CnsAvatar, CounsellingTabs, useL, type Msg } from './common';

type BoardRow = { therapist_id: string; full_name: string; photo_path: string | null; waiting_count: number; since: string };
type QueueRow = {
  waiting_id: string; beneficiary_id: string; beneficiary_name: string; person_code: string | null;
  phone: string | null; session_type: string; kind: string; status: string; created_at: string; position: number;
};

/**
 * The centre's waiting list, counsellor by counsellor: who is waiting, since when, and in what order.
 * The rows live in booking.waiting_list - the same list the centre has always had - and a recorded
 * session takes the person off it by itself.
 */
export function WaitingList() {
  const { L, f } = useL();
  const [open, setOpen] = useState<{ id: string; name: string } | null>(null);
  const [msg, setMsg] = useState<Msg>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    const [board, bens] = await Promise.all([
      callCns('cns_waiting_board'),
      supabase.from('cns_beneficiaries').select('beneficiary_id,person_code,full_name,phone')
        .eq('is_active', true).order('full_name').limit(2000),
    ]);
    return {
      rows: ((board.rows as BoardRow[]) ?? []),
      beneficiaries: ((bens.data as { beneficiary_id: string; full_name: string; person_code: string | null; phone: string | null }[]) ?? []),
      loadError: board.ok ? (bens.error?.message ?? '') : String(board.msg ?? ''),
    };
  }, []);

  const total = (data?.rows ?? []).reduce((n, r) => n + Number(r.waiting_count ?? 0), 0);

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('قائمة الانتظار', 'Waiting list')}</h1>
          <p className="muted">{L('كل مشير وعنده كام مستفيد مستني، ومن إمتى. الترتيب بإيدك: طلّع اللي فوق أو نزّل اللي تحت.',
                                       'Each counsellor and how many are waiting for them, since when. You set the order: move a name up or down.')}</p>
        </div>
        <Chip tone="blue">{L('المستنيين', 'Waiting')}: {f.number(total)}</Chip>
      </header>

      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && !open && <Notice kind={msg.kind}>{msg.text}</Notice>}

      {loading && !data ? <div className="pad"><Spinner /></div>
        : (data?.rows ?? []).length === 0 ? <Empty>{L('مفيش حد مستني دلوقتي.', 'Nobody is waiting right now.')}</Empty>
        : (
          <div className="cns-cards">
            {(data!.rows).map((r) => (
              <article key={r.therapist_id} className="cns-card">
                <header className="cns-card__head">
                  <CnsAvatar path={r.photo_path} name={r.full_name} size={44} />
                  <div className="cns-card__who">
                    <b>{r.full_name}</b>
                    <span className="muted">{L('أقدم واحد من', 'Oldest since')} {f.date(r.since)}</span>
                  </div>
                  <Chip tone="amber">{f.number(r.waiting_count)}</Chip>
                </header>
                <button type="button" className="cns-card__more" onClick={() => setOpen({ id: r.therapist_id, name: r.full_name })}>
                  {L('افتح القائمة ←', 'Open the list →')}</button>
              </article>
            ))}
          </div>
        )}

      {open && (
        <QueueDrawer therapistId={open.id} therapistName={open.name}
                     beneficiaries={data?.beneficiaries ?? []}
                     onClose={() => setOpen(null)}
                     onChanged={async (m) => { setMsg(m); await reload(); }} />
      )}
    </>
  );
}

function QueueDrawer({ therapistId, therapistName, beneficiaries, onClose, onChanged }: {
  therapistId: string; therapistName: string;
  beneficiaries: { beneficiary_id: string; full_name: string; person_code: string | null; phone: string | null }[];
  onClose: () => void; onChanged: (m: Msg) => void;
}) {
  const { L, ar, f } = useL();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [pick, setPick] = useState('');
  const [type, setType] = useState<'individual' | 'couple'>('individual');

  const { data, loading, error, reload } = useLoad(async () => {
    const r = await callCns('cns_waiting_queue', { p_therapist_id: therapistId });
    return { rows: ((r.rows as QueueRow[]) ?? []), loadError: r.ok ? '' : String(r.msg ?? '') };
  }, [therapistId]);

  const run = async (name: string, args: Record<string, unknown>) => {
    setBusy(true);
    const r = await callCns(name, args);
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { await reload(); onChanged(n); }
    return r;
  };

  const rows = data?.rows ?? [];

  return (
    <Drawer title={L('قائمة انتظار', 'Waiting list') + ' — ' + therapistName} onClose={onClose} wide>
      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      <h3 className="h3">{L('ضيف مستفيد للقائمة', 'Add someone to the list')}</h3>
      <div className="grid2" style={{ alignItems: 'end' }}>
        <SearchSelect label={L('المستفيد', 'The beneficiary')} value={pick} onChange={setPick}
                      placeholder={L('اكتب الاسم أو افتح القايمة', 'Type the name or open the list')}
                      options={beneficiaries.map((b) => ({
                        value: b.beneficiary_id, label: b.full_name,
                        sub: [b.person_code, b.phone].filter(Boolean).join(' · '),
                      }))} />
        <SelectField label={L('نوع الجلسة', 'Session type')} value={type} onChange={(e) => setType(e.target.value as 'individual' | 'couple')}
                     options={[['individual', L('فردية', 'Individual')], ['couple', L('زوجية', 'Couple')]]} />
      </div>
      <div className="row" style={{ justifyContent: 'flex-end', marginTop: -4 }}>
        <button className="btn btn--primary btn--small" disabled={busy || !pick}
                onClick={async () => { const r = await run('cns_waiting_add', { p_beneficiary_id: pick, p_therapist_id: therapistId, p_session_type: type }); if (r.ok) setPick(''); }}>
          {L('ضيف للقائمة', 'Add to the list')}</button>
      </div>

      <h3 className="h3" style={{ marginTop: 18 }}>{L('الترتيب', 'The order')}</h3>
      <p className="muted small">{L('اللي فوق بيتعرض الأول. أول ما تتسجل جلسة للمستفيد مع المشير ده، بيخرج من القائمة لوحده.',
                                     'The top row goes first. As soon as a session is recorded for that beneficiary with this counsellor, the row leaves the list by itself.')}</p>
      {loading && !data ? <Spinner /> : rows.length === 0 ? <Empty>{L('مفيش حد مستني للمشير ده.', 'Nobody is waiting for this counsellor.')}</Empty> : (
        <table className="table wl-table">
          <thead><tr>
            <th>#</th><th>{L('المستفيد', 'Beneficiary')}</th><th>{L('من إمتى', 'Since')}</th>
            <th>{L('نوع الجلسة', 'Session')}</th><th />
          </tr></thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={r.waiting_id}>
                <td className="mono">{i + 1}</td>
                <td>
                  <div className="wl-who">
                    <b>{r.beneficiary_name}</b>
                    {r.kind === 'returning'
                      ? <Chip tone="green">{L('عائد', 'Returning')}</Chip>
                      : <Chip tone="blue">{L('جديد', 'New')}</Chip>}
                  </div>
                  <div className="muted small mono">{[r.person_code, r.phone].filter(Boolean).join(' · ')}</div>
                </td>
                <td className="muted small" style={{ whiteSpace: 'nowrap' }}>{f.date(r.created_at)}</td>
                <td style={{ whiteSpace: 'nowrap' }}>{r.session_type === 'couple' ? L('زوجية', 'Couple') : L('فردية', 'Individual')}</td>
                <td>
                  <div className="wl-acts">
                    <button className="btn btn--ghost btn--small" disabled={busy || i === 0} title={L('فوق', 'Up')}
                            onClick={() => void run('cns_waiting_move', { p_waiting_id: r.waiting_id, p_direction: -1 })}>↑</button>
                    <button className="btn btn--ghost btn--small" disabled={busy || i === rows.length - 1} title={L('تحت', 'Down')}
                            onClick={() => void run('cns_waiting_move', { p_waiting_id: r.waiting_id, p_direction: 1 })}>↓</button>
                    <button className="btn btn--ghost btn--small" disabled={busy}
                            onClick={() => void run('cns_waiting_remove', { p_waiting_id: r.waiting_id })}>{L('شيل', 'Remove')}</button>
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </Drawer>
  );
}
