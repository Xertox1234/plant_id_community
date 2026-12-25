import { useEffect, useRef, useState, type ReactNode } from 'react';
import { Link, NavLink } from 'react-router-dom';
import {
  Activity,
  BookOpen,
  CalendarDays,
  Home,
  LogIn,
  LogOut,
  Menu,
  MessagesSquare,
  Moon,
  Plus,
  ScanSearch,
  Search,
  Settings as SettingsIcon,
  Sprout,
  Sun,
  X,
} from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { useTheme } from '../contexts/ThemeContext';
import {
  UnreadNotificationsProvider,
  useUnreadNotifications,
} from '../contexts/UnreadNotificationsContext';
import NotificationBell from '../components/layout/NotificationBell';
import MessagesLink from '../components/layout/MessagesLink';
import UserMenu from '../components/layout/UserMenu';
import CommandPalette from '../components/CommandPalette';
import { RAIL_CONTAINER_ID } from '../components/layout/RailSlot';
import { useBodyScrollLock } from '../hooks/useBodyScrollLock';
import { useModalFocus } from '../hooks/useModalFocus';
import { useMediaQuery } from '../hooks/useMediaQuery';
import BrandMark from '../components/ui/BrandMark';
import CountBadge from '../components/ui/CountBadge';

// Computed once at module load, not per-render — the platform doesn't change
// mid-session. iPad/iPhone included: the desktop `⌘` glyph is the right hint
// on an external-keyboard iPad, and this is a display label, not a feature gate.
const isMac = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/.test(navigator.userAgent || '');

// Tailwind's `md` breakpoint (48rem), where the drawer turns `md:hidden`.
const DRAWER_HIDDEN_MEDIA_QUERY = '(min-width: 48rem)';

const NAV = [
  { to: '/', label: 'Home', icon: Home, end: true },
  { to: '/identify', label: 'Identify', icon: ScanSearch, end: false },
  { to: '/events', label: 'Events', icon: CalendarDays, end: false },
  { to: '/forum', label: 'Forum', icon: MessagesSquare, end: false },
  { to: '/blog', label: 'Blog', icon: BookOpen, end: false },
  { to: '/my-plants', label: 'My Plants', icon: Sprout, end: false },
  { to: '/diagnose', label: 'Diagnose', icon: Activity, end: false },
];

function navClass({ isActive }: { isActive: boolean }) {
  return `flex items-center gap-2.5 rounded-md px-3 py-2 text-body-sm font-medium transition-colors ${
    isActive ? 'app-nav-active' : 'text-ink-2 hover:bg-surface-2/70 hover:text-ink'
  }`;
}

interface NavItemsProps {
  onNavigate?: () => void;
}
function NavItems({ onNavigate }: NavItemsProps) {
  const { unreadCount } = useUnreadNotifications();
  return (
    <>
      {NAV.map(({ to, label, icon: Icon, end }) => (
        <NavLink key={to} to={to} end={end} onClick={onNavigate} className={navClass}>
          <Icon className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
          {label}
          {to === '/forum' && unreadCount > 0 && (
            <span className="ml-auto" aria-label={`${unreadCount} unread notifications`}>
              <CountBadge count={unreadCount} />
            </span>
          )}
        </NavLink>
      ))}
    </>
  );
}

interface SideFootProps {
  onNavigate?: () => void;
  /** Rows shown above Settings (the drawer's phone-only theme toggle). */
  children?: ReactNode;
}
function SideFoot({ onNavigate, children }: SideFootProps) {
  const { isAuthenticated, logout } = useAuth();
  const handleLogout = async () => {
    await logout();
    onNavigate?.();
  };
  return (
    <nav aria-label="Account" className="mt-auto flex flex-col gap-0.5">
      {children}
      <NavLink to="/settings" onClick={onNavigate} className={navClass}>
        <SettingsIcon className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
        Settings
      </NavLink>
      {isAuthenticated ? (
        <button
          onClick={handleLogout}
          className="flex items-center gap-2.5 rounded-md px-3 py-2 text-left text-body-sm font-medium text-ink-2 transition-colors hover:bg-surface-2/70 hover:text-ink"
        >
          <LogOut className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
          Log out
        </button>
      ) : (
        <NavLink to="/login" onClick={onNavigate} className={navClass}>
          <LogIn className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
          Log in
        </NavLink>
      )}
      <div className="mt-2 flex gap-3 px-3 text-micro text-ink-3">
        <Link to="/privacy" onClick={onNavigate} className="hover:text-ink hover:underline">
          Privacy
        </Link>
        <Link to="/terms" onClick={onNavigate} className="hover:text-ink hover:underline">
          Terms
        </Link>
        <Link to="/delete-account" onClick={onNavigate} className="hover:text-ink hover:underline">
          Delete account
        </Link>
      </div>
    </nav>
  );
}

interface BrandProps {
  onNavigate?: () => void;
}
function Brand({ onNavigate }: BrandProps) {
  return (
    <Link
      to="/"
      onClick={onNavigate}
      className="flex items-center gap-2.5 px-2"
      aria-label="Houseplant MD home"
    >
      <BrandMark size={34} />
      <span className="text-body leading-tight font-semibold text-ink">
        Houseplant MD
        {/* Deliberately below the `micro` (11px) floor: the tagline sits in a
            fixed ~236px sidebar under the wordmark, and 11px wraps it. Audited
            and kept — not an un-migrated legacy size. */}
        <small className="block font-mono text-[9.5px] tracking-[0.14em] text-ink-3 uppercase">
          The plant clinic
        </small>
      </span>
    </Link>
  );
}

interface AppShellProps {
  children: ReactNode;
}
export default function AppShell({ children }: AppShellProps) {
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const { isAuthenticated } = useAuth();
  const { mode, toggleMode } = useTheme();
  const themeLabel = mode === 'dark' ? 'Switch to light mode' : 'Switch to dark mode';
  const closeDrawer = () => setDrawerOpen(false);
  const drawerRef = useRef<HTMLElement>(null);

  // Focus to Close menu on open and back to Open menu on close, Escape, and
  // the Tab trap (todo 400). Route changes close the drawer through each
  // link's onNavigate, not through this hook.
  useModalFocus(drawerOpen, drawerRef, closeDrawer);

  // Close the drawer whenever it is open at md or wider (todo 420). CSS alone
  // only hides it there, so an open drawer kept its Tab trap -- which then
  // wrapped to hidden controls and swallowed every Tab -- and its scroll lock.
  // useMediaQuery reads the query on mount and stays subscribed, so a drawer
  // that is open while md ALREADY matches closes too, not only one that sees
  // a narrow-to-wide `change` event (todo 488).
  const drawerHidden = useMediaQuery(DRAWER_HIDDEN_MEDIA_QUERY);
  const mainRef = useRef<HTMLElement>(null);
  const closedOnWidenRef = useRef(false);
  useEffect(() => {
    if (drawerOpen && drawerHidden) {
      closedOnWidenRef.current = true;
      setDrawerOpen(false);
    }
  }, [drawerOpen, drawerHidden]);

  // After that auto-close, move focus to <main> (todo 488, owner decision).
  // useModalFocus restores focus to the Open menu trigger, but the trigger is
  // md:hidden at this width, so focus() is a no-op and focus fell to <body>.
  // This runs after that restore: React runs every effect cleanup in a commit
  // before any effect setup. That ordering holds only while useModalFocus
  // restores SYNCHRONOUSLY in its cleanup; a deferred restore (rAF, timeout)
  // would land after this and pull focus back to the hidden trigger. The
  // widen tests re-check focus after a deferred flush to pin it (todo 509).
  // Other closes (Escape, Close menu, a link) leave the ref false and keep the
  // restore to the trigger; the reset below makes the redirect one-shot.
  // preventScroll: <main> is tall, and focusing it must not move the page the
  // way the old fall-to-<body> never did (todo 509).
  useEffect(() => {
    if (drawerOpen || !closedOnWidenRef.current) return;
    closedOnWidenRef.current = false;
    mainRef.current?.focus({ preventScroll: true });
  }, [drawerOpen]);

  // Cmd/Ctrl+K opens the command palette from anywhere. The functional
  // update makes an already-open palette a no-op — the simplest guard
  // against a repeat-open, rather than sniffing what currently has focus.
  // Also closes the drawer: both are full-screen overlays, and opening the
  // palette on top of an already-open mobile drawer stacked two dialogs.
  useEffect(() => {
    const handleKeyDown = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setDrawerOpen(false);
        setPaletteOpen((open) => (open ? open : true));
      }
    };
    document.addEventListener('keydown', handleKeyDown);
    return () => document.removeEventListener('keydown', handleKeyDown);
  }, []);

  // Body scroll lock while the drawer is open — shared, ref-counted with
  // CommandPalette (see useBodyScrollLock) so the two compose correctly
  // when both are open at once (closing one must never unlock under the
  // other, or leave the page locked forever).
  useBodyScrollLock(drawerOpen);

  return (
    <UnreadNotificationsProvider>
      <CommandPalette open={paletteOpen} onClose={() => setPaletteOpen(false)} />
      <div className="min-h-screen">
        <div className="canopy-ground" aria-hidden="true" />
        <a href="#main-content" className="skip-nav">
          Skip to main content
        </a>
        <div className="app-shell mx-auto flex min-h-screen w-full max-w-[1500px]">
          {/* Sidebar (desktop) */}
          <aside className="sticky top-0 hidden h-screen w-[236px] flex-none flex-col gap-6 border-r border-line app-page px-3.5 py-5 md:flex">
            <Brand />
            <nav aria-label="Main" className="flex flex-col gap-0.5">
              <NavItems />
            </nav>
            <SideFoot />
          </aside>

          {/* Mobile drawer */}
          {drawerOpen && (
            <div className="fixed inset-0 z-50 md:hidden">
              <div
                className="absolute inset-0 bg-abyss/70"
                onClick={closeDrawer}
                aria-hidden="true"
              />
              <aside
                ref={drawerRef}
                role="dialog"
                aria-modal="true"
                aria-label="Menu"
                className="absolute inset-y-0 left-0 flex w-[260px] flex-col gap-6 border-r border-line app-page px-3.5 py-5"
              >
                <div className="flex items-center justify-between">
                  <Brand onNavigate={closeDrawer} />
                  <button
                    data-autofocus
                    onClick={closeDrawer}
                    aria-label="Close menu"
                    className="rounded-md p-2 text-ink-3 hover:bg-surface-2"
                  >
                    <X className="h-5 w-5" aria-hidden="true" />
                  </button>
                </div>
                <nav aria-label="Main" className="flex flex-col gap-0.5">
                  <NavItems onNavigate={closeDrawer} />
                </nav>
                <SideFoot onNavigate={closeDrawer}>
                  {isAuthenticated && (
                    <button
                      type="button"
                      onClick={toggleMode}
                      className={`${navClass({ isActive: false })} min-h-11 text-left min-[375px]:hidden`}
                    >
                      {mode === 'dark' ? (
                        <Sun className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
                      ) : (
                        <Moon className="h-[17px] w-[17px] opacity-85" aria-hidden="true" />
                      )}
                      {themeLabel}
                    </button>
                  )}
                </SideFoot>
              </aside>
            </div>
          )}

          {/* Main column */}
          <div className="flex min-w-0 flex-1 flex-col app-page">
            {/* Signed in, seven 44px controls have to fit a phone (audit F302):
                tight gaps and gutters below `sm`, and under 375px the theme
                toggle moves into the drawer. */}
            <header className="sticky top-0 z-40 flex items-center gap-1 border-b border-line app-page px-2 py-3.5 sm:gap-3 sm:px-4 md:px-7">
              <button
                onClick={() => setDrawerOpen(true)}
                className="grid h-11 w-11 shrink-0 place-items-center rounded-md text-ink-3 hover:bg-surface-2 md:hidden"
                aria-label="Open menu"
                aria-expanded={drawerOpen}
              >
                <Menu className="h-5 w-5" aria-hidden="true" />
              </button>
              <button
                type="button"
                onClick={() => setPaletteOpen(true)}
                aria-label="Search plants, posts, people…"
                className="flex min-h-11 min-w-11 max-w-[430px] flex-1 items-center gap-2.5 rounded-pill border border-line bg-surface-2/70 px-3 py-2.5 sm:min-h-0 sm:px-4 text-body-sm text-ink-3 transition-colors hover:border-line-2"
              >
                <Search className="h-[15px] w-[15px] shrink-0" aria-hidden="true" />
                {/* min-w-0 + truncate: without them this button's intrinsic width
                    floors the flex row and the auth actions overflow the viewport
                    at 375px (todo 331). No effect once there is room to lay out. */}
                <span className="min-w-0 truncate">Search plants, posts, people…</span>
                <kbd
                  aria-hidden="true"
                  className="ml-auto hidden shrink-0 rounded-sm border border-line-2 px-1.5 py-0.5 font-mono text-micro sm:block"
                >
                  {isMac ? '⌘K' : 'Ctrl K'}
                </kbd>
              </button>
              <div className="ml-auto flex items-center gap-1 sm:gap-2">
                <Link
                  to="/forum/new-thread"
                  aria-label="New post"
                  title="New post"
                  className="grid h-11 w-11 shrink-0 place-items-center sm:h-[38px] sm:w-[38px] rounded-md border border-line bg-surface-2/60 text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink"
                >
                  <Plus className="h-4 w-4" aria-hidden="true" />
                </Link>
                <button
                  type="button"
                  onClick={toggleMode}
                  aria-label={themeLabel}
                  aria-pressed={mode === 'dark'}
                  title={themeLabel}
                  className={`grid h-11 w-11 shrink-0 place-items-center rounded-md border border-line bg-surface-2/60 text-ink-2 transition-colors hover:bg-surface-2 hover:text-ink sm:h-[38px] sm:w-[38px] ${
                    isAuthenticated ? 'max-[375px]:hidden' : ''
                  }`}
                >
                  {mode === 'dark' ? (
                    <Sun className="h-4 w-4" aria-hidden="true" />
                  ) : (
                    <Moon className="h-4 w-4" aria-hidden="true" />
                  )}
                </button>
                {isAuthenticated && <MessagesLink />}
                {isAuthenticated && <NotificationBell />}
                {isAuthenticated ? (
                  <UserMenu />
                ) : (
                  <Link
                    to="/signup"
                    className="canopy-cta rounded-pill px-4 py-2 text-body-sm font-semibold"
                  >
                    Sign up
                  </Link>
                )}
              </div>
            </header>
            <div className="flex min-w-0 flex-1">
              <main
                id="main-content"
                ref={mainRef}
                tabIndex={-1}
                className="min-w-0 flex-1 focus:outline-none"
              >
                {children}
              </main>
              <aside
                id={RAIL_CONTAINER_ID}
                className="app-rail hidden w-[300px] flex-none flex-col gap-7 border-l border-line px-5 py-6 xl:flex"
                aria-label="Related"
              />
            </div>
          </div>
        </div>
      </div>
    </UnreadNotificationsProvider>
  );
}
