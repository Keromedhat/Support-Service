import { NavLink } from 'react-router-dom';
import { useI18n, type TextKey } from '../lib/i18n';

/** A strip of tabs that folds two or three of the manager's screens into one entry of the menu.
 *  It is the same look as the Service and the Centre strips, so a manager reads one pattern everywhere. */
export function HubTabs({ items, label }: { items: { to: string; label: TextKey }[]; label: TextKey }) {
  const { t } = useI18n();
  return (
    <nav className="tabs tabs--hub" aria-label={t(label)}>
      {items.map((x) => <NavLink key={x.to} to={x.to} className="tabs__item">{t(x.label)}</NavLink>)}
    </nav>
  );
}

/** The manager's four merged sections. Each one is a single line in the menu and a strip on the page. */
export const HUB = {
  dash: [
    { to: '/managers/dashboard/combined', label: 'dashPageCombined' as TextKey },
    { to: '/managers/dashboard/courses', label: 'dashPageCourses' as TextKey },
    { to: '/managers/dashboard/centre', label: 'dashPageCentre' as TextKey },
    { to: '/managers/dashboard/money', label: 'dashPageMoney' as TextKey },
    { to: '/managers/dashboard/targets', label: 'dashPageTargets' as TextKey },
  ],
  courses: [
    { to: '/managers/courses', label: 'hubCourses' as TextKey },
    { to: '/managers/rounds', label: 'hubRounds' as TextKey },
  ],
  money: [
    { to: '/managers/payments', label: 'paymentsTab' as TextKey },
    { to: '/managers/discounts', label: 'discountRequests' as TextKey },
  ],
  categories: [
    { to: '/managers/categories', label: 'hubCatService' as TextKey },
    { to: '/managers/categories-counselling', label: 'hubCatCounselling' as TextKey },
  ],
  staff: [
    { to: '/managers/staff', label: 'staffTab' as TextKey },
    { to: '/managers/permissions', label: 'permTab' as TextKey },
  ],
};
