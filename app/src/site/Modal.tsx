import { useEffect, useRef, type ReactNode } from 'react';

/* The public site's dialog: a panel in the middle of the screen over a dimmed page.
   It closes with Escape, the × or a click on the dimmed page; the page behind it does not
   scroll while it is open; the keyboard stays inside it; and on a phone it fills the screen
   with its own scroll, so a long form is never trapped behind the browser's toolbar. */

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

export function Modal({ title, subtitle, onClose, closeLabel, children, footer, wide }: {
  title: string; subtitle?: string; onClose: () => void; closeLabel: string;
  children: ReactNode; footer?: ReactNode; wide?: boolean;
}) {
  const panel = useRef<HTMLDivElement>(null);
  const titleId = useRef(`m-${Math.random().toString(36).slice(2, 9)}`);

  useEffect(() => {
    const before = document.activeElement as HTMLElement | null;
    const body = document.body;
    const prevOverflow = body.style.overflow;
    const prevPad = body.style.paddingInlineEnd;
    // keep the page from jumping when the scrollbar goes away
    const gap = window.innerWidth - document.documentElement.clientWidth;
    body.style.overflow = 'hidden';
    if (gap > 0) body.style.paddingInlineEnd = `${gap}px`;

    const first = panel.current?.querySelector<HTMLElement>(FOCUSABLE);
    (first ?? panel.current)?.focus();

    return () => {
      body.style.overflow = prevOverflow;
      body.style.paddingInlineEnd = prevPad;
      before?.focus?.();
    };
  }, []);

  const onKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (e.key === 'Escape') { e.stopPropagation(); onClose(); return; }
    if (e.key !== 'Tab' || !panel.current) return;
    const items = [...panel.current.querySelectorAll<HTMLElement>(FOCUSABLE)].filter((el) => el.offsetParent !== null);
    if (items.length === 0) return;
    const first = items[0];
    const last = items[items.length - 1];
    if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
  };

  return (
    <div className="s-modal" onKeyDown={onKeyDown}>
      <div className="s-modal__scrim" onClick={onClose} />
      <div ref={panel} className={`s-modal__panel${wide ? ' s-modal__panel--wide' : ''}`}
           role="dialog" aria-modal="true" aria-labelledby={titleId.current} tabIndex={-1}>
        <header className="s-modal__head">
          <div className="s-modal__titles">
            <h2 id={titleId.current}>{title}</h2>
            {subtitle && <p>{subtitle}</p>}
          </div>
          <button type="button" className="s-iconbtn" aria-label={closeLabel} onClick={onClose}>×</button>
        </header>
        <div className="s-modal__body">{children}</div>
        {footer && <footer className="s-modal__foot">{footer}</footer>}
      </div>
    </div>
  );
}
