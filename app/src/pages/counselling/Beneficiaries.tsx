import { useEffect, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { BeneficiaryDetail } from './BeneficiaryDetail';
import { BookingForm } from './BookingForm';
import { BeneficiaryForm } from './BeneficiaryForm';
import { CounsellingTabs, downloadCsv, Pager, printBlock, useL, type CnsBeneficiary, type Msg } from './common';

type Filter = 'active' | 'archived' | 'banned' | 'debt';
const PAGE = 25;

/** The centre's beneficiaries: search, filter, page, open a file, or book for one. */
export function Beneficiaries() {
  const { L, f } = useL();
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<Filter>('active');
  const [page, setPage] = useState(1);
  // a file can be opened from the address too (/counselling/beneficiaries?file=<id>), so it can be linked or printed
  const [sp] = useSearchParams();
  const [open, setOpen] = useState<string | null>(sp.get('file'));
  const [book, setBook] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    const r = await supabase.from('cns_beneficiaries').select('*').order('full_name').limit(2000);
    return { rows: (r.data as CnsBeneficiary[]) ?? [], loadError: r.error?.message ?? '' };
  }, []);
  useEffect(() => { setPage(1); }, [q, filter]);

  const filtered = useMemo(() => (data?.rows ?? []).filter((b) => {
    if (filter === 'active' && (!b.is_active || b.archived_at)) return false;
    if (filter === 'archived' && !b.archived_at) return false;
    if (filter === 'banned' && !b.is_banned) return false;
    if (filter === 'debt' && Number(b.outstanding) <= 0) return false;
    const t = q.trim().toLowerCase();
    return !t || `${b.full_name} ${b.phone ?? ''} ${b.person_code ?? ''}`.toLowerCase().includes(t);
  }), [data, q, filter]);
  const pages = Math.max(1, Math.ceil(filtered.length / PAGE));
  const rows = filtered.slice((page - 1) * PAGE, page * PAGE);

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('المستفيدون', 'Beneficiaries')}</h1>
          <p className="muted">{L('ملف كل مستفيد: بياناته وموبايلاته وجلساته ومخالفاته، والحجز له من نفس المكان.',
                                   'Each beneficiary file: details, phones, sessions and violations - and book for them from here.')}</p>
        </div>
        <span className="row" style={{ gap: 6 }}>
          <button className="btn btn--primary btn--small" onClick={() => setAdding(true)}>
            <Icon d={icons.userPlus} size={16} /> {L('مستفيد جديد', 'New beneficiary')}</button>
          <button className="btn btn--ghost btn--small" onClick={() => downloadCsv(`beneficiaries-${filter}.csv`,
            [L('الاسم', 'Name'), L('الكود', 'Code'), L('الموبايل', 'Mobile'), L('السن', 'Age'), L('متزوج', 'Married'),
             L('جلسات', 'Sessions'), L('حضر', 'Attended'), L('متأخرات', 'Outstanding'), L('موقوف', 'Banned'), L('مؤرشف', 'Archived')],
            filtered.map((b) => [b.full_name, b.person_code ?? '', b.phone ?? '', b.age ?? '', b.is_married ? 'نعم' : '',
              b.sessions_total, b.sessions_attended, b.outstanding, b.is_banned ? 'نعم' : '', b.archived_at ? 'نعم' : '']))}>
            {L('CSV', 'CSV')}</button>
          <button className="btn btn--ghost btn--small" onClick={() => printBlock(L('المستفيدون', 'Beneficiaries'))}>{L('طباعة', 'Print')}</button>
        </span>
      </header>

      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      <div className="card card--flush">
        <div className="card-bar" style={{ flexWrap: 'wrap', gap: 8 }}>
          <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم أو الموبايل أو الكود', 'Search by name, mobile or code')} />
          <select className="field__input field__select" style={{ maxWidth: 190 }} value={filter} onChange={(e) => setFilter(e.target.value as Filter)}>
            <option value="active">{L('النشطون', 'Active')}</option>
            <option value="banned">{L('الموقوفون', 'Banned')}</option>
            <option value="debt">{L('عليهم متأخرات', 'With outstanding money')}</option>
            <option value="archived">{L('المؤرشفون', 'Archived')}</option>
          </select>
        </div>
        {loading && !data ? <div className="pad"><Spinner /></div> : rows.length === 0 ? <Empty>{L('مفيش نتايج', 'No matches')}</Empty> : (
          <>
            <table className="table">
              <thead><tr><th>{L('الاسم', 'Name')}</th><th className="hide-sm">{L('الكود', 'Code')}</th><th>{L('الموبايل', 'Mobile')}</th>
                <th className="hide-sm">{L('السن / الحالة', 'Age / marital')}</th><th>{L('جلسات', 'Sessions')}</th><th>{L('متأخرات', 'Outstanding')}</th><th /></tr></thead>
              <tbody>
                {rows.map((b) => (
                  <tr key={b.beneficiary_id}>
                    <td>{b.full_name}{b.is_banned && <Chip tone="red">{L('موقوف', 'Banned')}</Chip>}
                      {b.archived_at && <Chip tone="grey">{L('مؤرشف', 'Archived')}</Chip>}</td>
                    <td className="hide-sm mono">{b.person_code ?? '—'}</td>
                    <td><bdi className="mono">{b.phone ?? '—'}</bdi></td>
                    <td className="hide-sm muted small">{b.age ?? '—'} / {b.is_married == null ? '—' : b.is_married ? L('متزوج', 'Married') : L('أعزب', 'Single')}</td>
                    <td>{f.number(b.sessions_attended)} / {f.number(b.sessions_total)}</td>
                    <td>{Number(b.outstanding) > 0 ? f.money(b.outstanding) : '—'}</td>
                    <td className="row" style={{ justifyContent: 'flex-end' }}>
                      <button className="btn btn--ghost btn--small" onClick={() => setOpen(b.beneficiary_id)}>{L('الملف', 'File')}</button>
                      <button className="btn btn--primary btn--small" disabled={b.is_banned || !!b.archived_at} onClick={() => setBook(b.beneficiary_id)}>
                        <Icon d={icons.calendar} size={15} /> {L('احجز له', 'Book')}</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <Pager page={page} pages={pages} onPage={setPage} total={filtered.length} />
          </>
        )}
      </div>

      {open && <BeneficiaryDetail beneficiaryId={open} onClose={() => setOpen(null)} onChanged={async (m) => { setMsg(m); await reload(); }} />}
      {book && <BookingForm initialBeneficiary={book} onClose={() => setBook(null)} onSaved={async () => { await reload(); }} />}
      {adding && <BeneficiaryForm onClose={() => setAdding(false)}
                                  onSaved={async () => { setAdding(false); setMsg({ kind: 'success', text: L('اتضاف المستفيد.', 'Beneficiary added.') }); await reload(); }} />}
    </>
  );
}
