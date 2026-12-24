import { useEffect, useRef, type RefObject } from 'react';

// Disabled controls and tabindex="-1" are not in the Tab order, so they must
// not be the wrap targets either: the picker's last control is a "Load more"
// button that is disabled while a page loads.
const FOCUSABLE =
  'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), ' +
  'textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

const isRadio = (el: Element | null): el is HTMLInputElement =>
  el instanceof HTMLInputElement && el.type === 'radio';

const sameGroup = (a: Element | null, b: Element | null) =>
  isRadio(a) && isRadio(b) && a.name !== '' && a.name === b.name && a.form === b.form;

/** Where Tab lands on reaching `el`: a radio group is one stop, its checked radio if any. */
const tabStop = (el: HTMLElement, all: HTMLElement[]) =>
  all.find((other) => sameGroup(el, other) && (other as HTMLInputElement).checked) ?? el;

const follows = (el: Node, other: Node) =>
  (other.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING) !== 0;

/** The dialogs now open, in the order they opened. */
const openDialogs: RefObject<HTMLElement | null>[] = [];

/** Whether another open dialog is over `mine`: inside it, or opened after it. */
function isCovered(mine: RefObject<HTMLElement | null>): boolean {
  const within = (outer: typeof mine, inner: typeof mine) =>
    outer.current !== null && inner.current !== null && outer.current.contains(inner.current);
  // One inside another that opens with it comes first here: child effects run first.
  return openDialogs.some(
    (other, i) =>
      other !== mine &&
      (within(mine, other) || (i > openDialogs.indexOf(mine) && !within(other, mine)))
  );
}

/**
 * Modal focus management for a `role="dialog"` + `aria-modal` panel (todo 396).
 *
 * While `open`:
 *   - the element marked `data-autofocus` inside `dialogRef` is focused;
 *   - Escape calls `onClose`;
 *   - Tab / Shift+Tab wrap inside the dialog instead of leaving it for the
 *     inert page behind it, unless another such dialog is over this one.
 * On close, focus returns to whatever was focused when the dialog opened.
 *
 * The trigger is captured ONCE per open. The effect that captures it depends
 * on `open` alone; `onClose` is read through a ref. Callers pass inline arrows
 * (`onClose={() => setOpen(false)}`), so an effect keyed on `onClose` re-ran on
 * every parent render. Each re-run re-captured `document.activeElement` -- by
 * then something INSIDE the dialog -- as the restore target, and yanked focus
 * back to the autofocused control.
 */
export function useModalFocus(
  open: boolean,
  dialogRef: RefObject<HTMLElement | null>,
  onClose: () => void
): void {
  const onCloseRef = useRef(onClose);
  useEffect(() => {
    onCloseRef.current = onClose;
  }, [onClose]);

  useEffect(() => {
    if (!open) return;
    // Capture the trigger BEFORE moving focus in: a React `autoFocus` runs
    // during commit, i.e. before this effect, so document.activeElement would
    // already be inside the dialog.
    const previouslyFocused = document.activeElement as HTMLElement | null;
    dialogRef.current?.querySelector<HTMLElement>('[data-autofocus]')?.focus();

    openDialogs.push(dialogRef);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        onCloseRef.current();
        return;
      }
      if (e.key !== 'Tab' || isCovered(dialogRef)) return;
      const dialog = dialogRef.current;
      if (!dialog) return;
      const focusables = Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE));
      if (focusables.length === 0) {
        e.preventDefault();
        return;
      }
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      const active = document.activeElement;
      // Focus outside the dialog (e.g. the browser moved it to <body> after
      // the focused control was removed) is pulled back in as well.
      const inside = active instanceof Node && dialog.contains(active);
      // Focus may also be on something outside the Tab order, such as a heading
      // before the first control: from there Tab would leave the dialog too.
      const atStart =
        !inside || active === first || sameGroup(active, first) || follows(first, active);
      const atEnd = !inside || active === last || sameGroup(active, last) || follows(active, last);
      if (e.shiftKey && atStart) {
        e.preventDefault();
        tabStop(last, focusables).focus();
      } else if (!e.shiftKey && atEnd) {
        e.preventDefault();
        tabStop(first, focusables).focus();
      }
    };
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('keydown', onKey);
      openDialogs.splice(openDialogs.indexOf(dialogRef), 1);
      // Restore synchronously, inside the cleanup. AppShell's widen auto-close
      // moves focus to <main> in an effect that must run AFTER this restore
      // (todos 488, 509); deferring it (rAF, timeout) would undo that.
      previouslyFocused?.focus?.();
    };
  }, [open, dialogRef]);
}
