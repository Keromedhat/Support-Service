import { useNavigate } from 'react-router-dom';
import { useL } from '../counselling/common';
import { ServiceTabs } from './common';
import { EnrollDrawer } from './EnrollDrawer';

/**
 * Support Service: a new booking.
 * The same drawer the person page and the round page open, here with nothing chosen yet:
 * pick the person (or add one), pick the open round, save. The database rule decides the price and the
 * capacity, exactly as it does from the other two places.
 */
export function NewBooking() {
  const { L } = useL();
  const nav = useNavigate();

  return (
    <>
      <ServiceTabs />
      <header className="page__head page__head--line">
        <h1 className="h1">{L('حجز جديد', 'New booking')}</h1>
        <p className="muted">{L('اختار الشخص والدفعة، والسعر بيتحدد من الدفعة.', 'Choose the person and the round. The price comes from the round.')}</p>
      </header>
      <EnrollDrawer onClose={() => nav('/service')} onDone={() => nav('/service')} />
    </>
  );
}
