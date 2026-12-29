import { useEffect } from 'react';
import { useData, useFormat } from '../lib/data';
import { useI18n } from '../lib/i18n';

/** The head of a printed page: the centre's name, what is printed, and the date. Screen readers keep it
 *  out of the way (it is hidden on screen and shown only by the print stylesheet). */
export function PrintHead({ title, subtitle }: { title: string; subtitle?: string }) {
  const { setting } = useData();
  const { lang } = useI18n();
  const f = useFormat();
  const org = setting('OrganizationName', lang === 'ar' ? 'مركز المساندة' : 'The centre');
  return (
    <div className="print-head" aria-hidden="true">
      <div className="print-head__org">{org}</div>
      <div className="print-head__title">{title}</div>
      {subtitle && <div className="print-head__sub">{subtitle}</div>}
      <div className="print-head__meta">
        {lang === 'ar' ? 'تاريخ الطباعة' : 'Printed'}: {f.dateTime(new Date().toISOString())}
      </div>
    </div>
  );
}

/** Print what is on the screen (the print stylesheet drops the menu, the tabs and the buttons). */
export function printPage() {
  window.print();
}

/** Mark the page while a drawer is open, so a print shows the drawer only. */
export function useDrawerPrint() {
  useEffect(() => {
    document.body.classList.add('has-drawer');
    return () => document.body.classList.remove('has-drawer');
  }, []);
}
