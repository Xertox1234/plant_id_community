import { useMemo, useRef, type FocusEvent } from 'react';

/**
 * Whether a control that may go has focus: spread `holder` on it. Still true once
 * the control has been taken off, of which the browser tells no one.
 */
export function useHeldFocus() {
  const heldRef = useRef(false);
  const holder = useMemo(
    () => ({
      onFocus: () => {
        heldRef.current = true;
      },
      onBlur: (e: FocusEvent) => {
        // Still the active element when it is the window that lost focus.
        if (document.activeElement !== e.target) heldRef.current = false;
      },
    }),
    []
  );
  return { heldRef, holder };
}
