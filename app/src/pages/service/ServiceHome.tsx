import { useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { rows, todayISO, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Avatar, Empty, Notice, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import type { CashRow } from '../../components/money';
import { closeEndedRounds, PaymentStatus, RoundStatus, ServiceTabs, type EnrollmentRow, type RoundRow } from './common';
import { EnrollmentPanel } from './EnrollmentPanel';

const SHOW = 8;   // rows per table; "+ N more" for the rest

/** Service home: what is happening today (the design of Dec 2026). Each row opens the side panel of that enrollment. */
export function ServiceHome() {
  const { t } = useI18n();
  const f = useFormat();
  const { me } = useAuth();
  const { setting } = useData();
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  const [panel, setPanel] = useState<number | null>(null);
  const [allRequests, setAllRequests] = useState(false);   // "+ N more" opens the whole list (it scrolls inside the box)
  const [allOwing, setAllOwing] = useState(false);

  const { data, loading, error, reload } = useLoad(async () => {
    await closeEndedRounds();
    const [cash, requests, owing, rounds] = await Promise.all([
      supabase.from('cash_book_service').select('cash_flow_type_id, amount').eq('entry_date', today),
      supabase.from('enrollment_balances').select('*').eq('status_id', 1).order('applied_at'),
      supabase.from('enrollment_balances').select('*').in('status_id', [1, 2, 3, 4]).gt('balance_due', 0).order('balance_due', { ascending: false }),
      supabase.from('round_summary').select('*').in('round_status_id', [2, 3]).eq('is_active', true).order('start_date'),
    ]);
    return {
      cash: rows<Pick<CashRow, 'cash_flow_type_id' | 'amount'>[]>(cash),
      requests: rows<EnrollmentRow[]>(requests),
      owing: rows<EnrollmentRow[]>(owing),
      rounds: rows<RoundRow[]>(rounds),
    };
  }, [today]);

  const cashIn = (data?.cash ?? []).filter((r) => r.cash_flow_type_id === 1).reduce((a, r) => a + Number(r.amount), 0);
  const cashOut = (data?.cash ?? []).filter((r) => r.cash_flow_type_id === 2).reduce((a, r) => a + Number(r.amount), 0);
  const owedTotal = (data?.owing ?? []).reduce((a, r) => a + Number(r.balance_due), 0);
  const firstName = (me?.full_name ?? '').trim().split(/\s+/)[0];
  const jump = (id: string) => document.getElementById(id)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  const courseRound = (e: EnrollmentRow) => `${e.content_name} – ${t('roundN', { n: e.round_number })}`;

  return (
    <>
      <ServiceTabs />
      <header className="hello">
        <div>
          <p className="hello__date"><Icon d={icons.calendar} size={16} /> {f.date(today)}</p>
          <h1 className="h1">{t('homeHello', { name: firstName })}</h1>
        </div>
        {data && (
          <nav className="jumps" aria-label={t('homeTab')}>
            <button type="button" className="jump" onClick={() => jump('home-cash')}><Icon d={icons.wallet} size={15} /> {t('homeCashToday')}</button>
            <button type="button" className="jump" onClick={() => jump('home-requests')}>{t('homeNewRequests')} <span className="jump__n">{data.requests.length}</span></button>
            <button type="button" className="jump" onClick={() => jump('home-owing')}>{t('homeStillToPay')} <span className="jump__n jump__n--red">{data.owing.length}</span></button>
            <button type="button" className="jump" onClick={() => jump('home-rounds')}>{t('homeRoundsShort')} <span className="jump__n">{data.rounds.length}</span></button>
          </nav>
        )}
      </header>
      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : data && (
        <div className="home2">
          {/* 1. today's cash + two summaries */}
          <div className="home2__top">
            <section className="cashcard" id="home-cash">
              <div className="cashcard__head">
                <span className="cashcard__icon"><Icon d={icons.wallet} size={20} /></span>
                <div>
                  <h2 className="cashcard__title">{t('homeCashToday')}</h2>
                  <p className="cashcard__sub">{t('homeCashSub')}</p>
                </div>
                <span className="cashcard__pill">{t('homeReceiptsN', { n: data.cash.length })}</span>
              </div>
              <div className="cashcard__nums">
                <div><span>{t('netOfDay')}</span><strong className="cashcard__big">{f.money(cashIn - cashOut)}</strong></div>
                <div><span>{t('moneyInTotal')}</span><strong>{f.money(cashIn)}</strong></div>
                <div><span>{t('moneyOutTotal')}</span><strong>{f.money(cashOut)}</strong></div>
              </div>
            </section>
            <div className="home2__side">
              <button type="button" className="sumcard" onClick={() => jump('home-requests')}>
                <span className="sumcard__icon"><Icon d={icons.clipboard} size={20} /></span>
                <span className="sumcard__text"><strong>{t('homePendingTitle')}</strong><span>{t('homePendingSub')}</span></span>
                <strong className="sumcard__value">{data.requests.length}</strong>
              </button>
              <button type="button" className="sumcard sumcard--red" onClick={() => jump('home-owing')}>
                <span className="sumcard__icon"><Icon d={icons.money} size={20} /></span>
                <span className="sumcard__text"><strong>{t('homeOwingTitleN', { n: data.owing.length })}</strong><span>{t('homeOwingSub')}</span></span>
                <strong className="sumcard__value text-red">{f.money(owedTotal)}</strong>
              </button>
            </div>
          </div>

          {/* 2. new requests */}
          <section className="card card--flush tcard" id="home-requests">
            <div className="tcard__head">
              <div>
                <h2 className="tcard__title">{t('homeNewRequests')} <span className="count-pill">{data.requests.length}</span></h2>
                <p className="muted small">{t('homeNewRequestsHint')}</p>
              </div>
              {data.requests.length > SHOW && (
                <button type="button" className="btn btn--ghost btn--small" aria-expanded={allRequests} onClick={() => setAllRequests(!allRequests)}>
                  {allRequests ? t('homeShowLess') : t('homeMoreN', { n: data.requests.length - SHOW })}
                </button>
              )}
            </div>
            {data.requests.length === 0 ? <Empty>{t('homeNoRequests')}</Empty> : (
              <div className={`table-wrap${allRequests ? ' home-box__scroll' : ''}`}>
                <table className="table">
                  <thead><tr><th>{t('colApplicant')}</th><th>{t('colCourseRound')}</th><th className="hide-sm">{t('colAppliedOn')}</th><th className="end">{t('colAction')}</th></tr></thead>
                  <tbody>
                    {(allRequests ? data.requests : data.requests.slice(0, SHOW)).map((e) => (
                      <tr key={e.enrollment_id} className="table__link" onClick={() => setPanel(e.enrollment_id)}>
                        <td><span className="who"><Avatar name={e.full_name} /><strong>{e.full_name}</strong></span></td>
                        <td><span className="tag">{courseRound(e)}</span></td>
                        <td className="hide-sm muted nowrap">{f.date(e.applied_at)}</td>
                        <td className="end">
                          <button type="button" className="btn btn--primary btn--tiny" onClick={(ev) => { ev.stopPropagation(); setPanel(e.enrollment_id); }}>
                            {t('confirmRequest')} <span className="flip" aria-hidden="true">→</span>
                          </button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          {/* 3. still to pay */}
          <section className="card card--flush tcard bal" id="home-owing">
            <div className="bal__head">
              <div>
                <h2 className="bal__title">{t('homeStillToPay')} <span className="count-pill count-pill--red">{f.number(data.owing.length)}</span></h2>
                <p className="bal__hint">{t('homeStillToPayHint')}</p>
              </div>
              <div className="bal__end">
                <div className="bal__total"><span>{t('totalStillToPay')}</span><strong>{f.money(owedTotal)}</strong></div>
                {data.owing.length > SHOW && (
                  <button type="button" className="bal__more" aria-expanded={allOwing} onClick={() => setAllOwing(!allOwing)}>
                    {allOwing ? t('homeShowLess') : t('homeMoreN', { n: data.owing.length - SHOW })}
                  </button>
                )}
              </div>
            </div>
            {data.owing.length === 0 ? <Empty>{t('homeNobodyOwes')}</Empty> : (
              <div className={`table-wrap${allOwing ? ' home-box__scroll' : ''}`}>
                <table className="table bal__table">
                  <thead><tr><th>{t('name')}</th><th className="hide-sm">{t('colCourseRound')}</th><th>{t('status')}</th><th className="num">{t('colAmount')}</th><th className="end">{t('colAction')}</th></tr></thead>
                  <tbody>
                    {(allOwing ? data.owing : data.owing.slice(0, SHOW)).map((e) => (
                      <tr key={e.enrollment_id} className="table__link" onClick={() => setPanel(e.enrollment_id)}>
                        <td><strong className="bal__name">{e.full_name}</strong></td>
                        <td className="hide-sm"><span className="bal__round">{courseRound(e)}</span></td>
                        <td><PaymentStatus name={e.payment_status} /></td>
                        <td className={`num bal__amount ${e.net_paid > 0 ? 'text-blue' : 'text-red'}`}>{f.money(e.balance_due)}</td>
                        <td className="end">
                          <button type="button" className="bal__pay" onClick={(ev) => { ev.stopPropagation(); setPanel(e.enrollment_id); }}>{t('recordPayment')}</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          {/* 4. rounds now */}
          <section id="home-rounds">
            <h2 className="tcard__title home2__h">{t('homeRoundsNow')} <span className="count-pill count-pill--grey">{f.number(data.rounds.length)}</span></h2>
            {data.rounds.length === 0 ? <div className="card"><Empty>{t('homeNoRounds')}</Empty></div> : (
              <div className="rcards">
                {data.rounds.map((r) => {
                  const taken = r.confirmed_count + r.attending_count + r.graduated_count;
                  const pct = r.max_capacity ? Math.min(100, Math.round((taken / r.max_capacity) * 100)) : null;
                  return (
                    <Link key={r.round_id} to={`/service/rounds/${r.round_id}`} className="rcard">
                      <span className="rcard__top">
                        <RoundStatus id={r.round_status_id} name={r.round_status} />
                        <span className="rcard__arrow" aria-hidden="true"><span className="flip">→</span></span>
                      </span>
                      <strong className="rcard__name">{r.content_name} – {t('roundN', { n: r.round_number })}</strong>
                      <span className="rcard__dates">{f.date(r.start_date)} → {f.date(r.end_date)}{r.leader_name ? ` · ${r.leader_name}` : ''}</span>
                      <span className="rcard__seats">
                        <span>{r.max_capacity ? t('seatsTaken', { n: taken, max: r.max_capacity }) : t('enrolledN', { n: taken })}{r.seats_left === 0 ? ` · ${t('homeFull')}` : ''}</span>
                        {pct != null && <strong className="rcard__pct">{pct}%</strong>}
                      </span>
                      {pct != null && <span className="bar" aria-hidden="true"><span style={{ width: `${pct}%` }} /></span>}
                    </Link>
                  );
                })}
              </div>
            )}
          </section>
        </div>
      )}

      {panel != null && <EnrollmentPanel enrollmentId={panel} onClose={() => setPanel(null)} onChanged={reload} />}
    </>
  );
}
