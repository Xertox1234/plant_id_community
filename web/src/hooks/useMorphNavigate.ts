/**
 * Client-side navigation inside a View Transition, for the My Plants card ↔
 * panel morph.
 *
 * React Router's `viewTransition` option only works with a data router; this
 * app mounts `<BrowserRouter>`, where it is silently ignored. And
 * `<BrowserRouter>` commits navigations inside `React.startTransition`, so
 * `flushSync(navigate)` would not flush them. So the update callback returns a
 * promise that settles when the new location has committed: an always-mounted
 * component calls `useMorphCommitSignal()`, whose layout effect (after the DOM
 * is written) fires the pending resolver. A short fallback settles it anyway,
 * so a navigation that never commits cannot freeze the page.
 *
 * Reduced motion is left to CSS (a 150 ms fade): only a missing API skips the
 * transition.
 */
import { useCallback, useLayoutEffect } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';

const FALLBACK_MS = 300;

let pendingCommit: (() => void) | null = null;

/** Call in a component that stays mounted across the morph's navigations. */
export function useMorphCommitSignal(): void {
  const { key } = useLocation();
  useLayoutEffect(() => {
    pendingCommit?.();
  }, [key]);
}

export function useMorphNavigate(): (to: string) => void {
  const navigate = useNavigate();
  return useCallback(
    (to: string) => {
      if (typeof document.startViewTransition !== 'function') {
        void navigate(to);
        return;
      }
      document.startViewTransition(
        () =>
          new Promise<void>((resolve) => {
            const settle = () => {
              clearTimeout(timer);
              if (pendingCommit === settle) pendingCommit = null;
              resolve();
            };
            const timer = setTimeout(settle, FALLBACK_MS);
            pendingCommit?.(); // an earlier morph still waiting: let it go
            pendingCommit = settle;
            void navigate(to);
          })
      );
    },
    [navigate]
  );
}
