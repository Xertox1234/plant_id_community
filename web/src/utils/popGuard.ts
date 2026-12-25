/**
 * First to hear the browser's Back and Forward. `main.tsx` imports this before
 * the router starts: Chrome calls the window's listeners in the order they were
 * added, capturing or not, so one added by a page would come after the router's.
 */
type PopGuard = (event: PopStateEvent) => void;

let guard: PopGuard | null = null;

window.addEventListener('popstate', (event) => guard?.(event));

export function setPopGuard(next: PopGuard | null) {
  guard = next;
}
