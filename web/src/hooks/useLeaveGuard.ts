import { useContext, useEffect, useRef, useState } from 'react';
import { UNSAFE_NavigationContext, useLocation, type To } from 'react-router-dom';
import { setPopGuard } from '../utils/popGuard';

interface HistoryState {
  /** Where React Router keeps an entry's place in the history. */
  idx?: number;
}

const placeInHistory = () => (window.history.state as HistoryState | null)?.idx;
const pathOf = (to: To) => (typeof to === 'string' ? to.split(/[?#]/)[0] : to.pathname);

/**
 * Asks before the page is left with something unsaved on it, while `active`.
 * The app runs on <BrowserRouter>, where React Router's own `useBlocker` does
 * not work, so the ways out are caught here: a link or `navigate()` anywhere in
 * the app (the sidebar, the command palette), the browser's Back and Forward,
 * and closing the tab, for which the browser asks in its own words. While
 * `asking`, show a dialog that calls `leave` or `stay`.
 *
 * Not caught: the page being taken away by its parent, as when the session ends
 * or the member logs out and `ProtectedLayout` redirects. Work that must survive
 * that has to be kept as a draft.
 */
export function useLeaveGuard(active: boolean) {
  const { navigator } = useContext(UNSAFE_NavigationContext);
  const { pathname } = useLocation();
  /** The way out that was stopped, to take after all. */
  const wayOutRef = useRef<(() => void) | null>(null);
  const releasedRef = useRef(false);
  const [asking, setAsking] = useState(false);

  useEffect(() => {
    if (!active) return;
    const ask = (wayOut: () => void) => {
      wayOutRef.current = wayOut;
      setAsking(true);
    };

    const { push, replace } = navigator;
    const guarded =
      (go: typeof push): typeof push =>
      (to, state, options) => {
        const path = pathOf(to);
        if (releasedRef.current || !path || path === pathname) go(to, state, options);
        else ask(() => go(to, state, options));
      };
    const guards = { push: guarded(push), replace: guarded(replace) };
    Object.assign(navigator, guards);

    const here = placeInHistory();
    const onPop = (e: PopStateEvent) => {
      if (releasedRef.current || window.location.pathname === pathname) return;
      // The address has changed already. Kept from the router, and put back.
      e.stopImmediatePropagation();
      const there = placeInHistory();
      const steps = here === undefined || there === undefined ? -1 : there - here || -1;
      window.history.go(-steps);
      ask(() => window.history.go(steps));
    };
    setPopGuard(onPop);

    const onUnload = (e: BeforeUnloadEvent) => {
      if (!releasedRef.current) e.preventDefault();
    };
    window.addEventListener('beforeunload', onUnload);

    return () => {
      Object.assign(navigator, { push, replace });
      setPopGuard(null);
      window.removeEventListener('beforeunload', onUnload);
    };
  }, [active, navigator, pathname]);

  /** Lets everything through from here on, for when the work is saved. */
  const release = () => {
    releasedRef.current = true;
  };
  return {
    asking,
    release,
    stay: () => setAsking(false),
    leave: () => {
      release();
      setAsking(false);
      wayOutRef.current?.();
    },
  };
}
