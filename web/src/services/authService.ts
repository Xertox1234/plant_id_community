/**
 * Authentication Service
 *
 * Handles all authentication-related API calls to the Django backend.
 * Uses cookie-based JWT authentication (HttpOnly cookies).
 *
 * API Endpoints (Django backend):
 * - GET  /api/v1/auth/csrf/ (fetch CSRF token)
 * - POST /api/v1/auth/login/
 * - POST /api/v1/auth/register/
 * - POST /api/v1/auth/logout/
 * - GET  /api/v1/auth/user/ (current user)
 */

import { logger } from '../utils/logger';
import { clearCsrfToken, getCsrfToken } from '../utils/csrf';
import { getOrCreateRequestId } from '../utils/requestId';
// Composer drafts are keyed by topic/board, not user, and sessionStorage
// outlives a logout — drop them so the next account in this tab never sees
// the previous one's unsent text (audit 2026-09-04 L4).
import { clearAllDrafts } from '../utils/forumDrafts';
import { coverUploads } from '../utils/eventCover';
import { rescanTracker } from './rescanTracker';
import { releaseBrowserPushOnLogout } from './pushService';
import type { User, LoginCredentials, SignupData, AuthResponse } from '../types/auth';
import type { ApiError } from '../types/api';
import { API_ORIGIN } from '@/config/api';
import { isGoogleOAuthUrl, urlOrigin } from '../utils/oauthOrigin';

// HTTPS in production is enforced where API_ORIGIN is defined (config/api.ts).

/**
 * The server refused a sign-in with 428 `policy_update_required`: this account has
 * not accepted the current Privacy Policy and Terms. Sending the same
 * credentials again with `accepted_terms: true` signs it in.
 */
export class PolicyConsentRequiredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'PolicyConsentRequiredError';
  }
}

const POLICY_UPDATED_FALLBACK =
  'The Privacy Policy and Terms of Service have changed. Please accept them to continue.';

/**
 * Login user with email and password
 */
export async function login(credentials: LoginCredentials): Promise<User> {
  try {
    // Get CSRF token from centralized utility (handles caching + meta tag/API fallback)
    const csrfToken = await getCsrfToken();
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Request-ID': getOrCreateRequestId(),
    };

    // Add CSRF token if available (required by Django backend)
    if (csrfToken) {
      headers['X-CSRFToken'] = csrfToken;
    }

    const response = await withRefreshLock(async () => {
      const answer = await fetch(`${API_ORIGIN}/api/v1/auth/login/`, {
        method: 'POST',
        headers,
        credentials: 'include', // Include cookies
        body: JSON.stringify(credentials),
      });
      if (answer.ok) markSessionChange();
      return answer;
    });

    if (!response.ok) {
      let errorData: Record<string, unknown>;
      try {
        errorData = await response.json();
      } catch {
        // Non-JSON body — an HTML error page. The observed prod trigger
        // (todo 298) is third-party-cookie blocking (Safari/incognito)
        // refusing the CSRF cookie, which Django answers with an HTML 403;
        // never let that parse exception's message ("Unexpected token '<'"
        // in Chrome, "The string did not match the expected pattern" in
        // Safari) reach the UI.
        logger.error('[authService] Non-JSON login error response', {
          status: response.status,
        });
        if (response.status === 403) {
          throw new Error(
            "Login couldn't start — if you're in a private window or Safari, allow cookies for this site and retry."
          );
        }
        throw new Error(`Login failed with status ${response.status}`);
      }

      if (response.status === 428 && errorData.code === 'policy_update_required') {
        throw new PolicyConsentRequiredError(
          typeof errorData.error === 'string' ? errorData.error : POLICY_UPDATED_FALLBACK
        );
      }

      logger.error('[authService] Login failed:', { status: response.status, error: errorData });

      // Canonical: {message: "..."} — the nested {errors: {detail: "..."}}
      // (e.g. account-lockout retry copy, or the field-level "Username or
      // password is incorrect") is more actionable than the terse top-level
      // message, so it's preferred when present.
      const nestedErrors = errorData.errors as Record<string, unknown> | undefined;
      const message =
        (typeof nestedErrors?.detail === 'string' && nestedErrors.detail) ||
        (typeof errorData.message === 'string' && errorData.message) ||
        'Login failed. Please try again.';

      throw new Error(message);
    }

    // Success-path parse is guarded the same way the error path above is
    // (todo 310). A 200 whose body isn't JSON — an HTML interstitial from a
    // proxy or CDN, a truncated response — would otherwise let the raw
    // `SyntaxError` ("Unexpected token '<'...") escape through the outer
    // catch and reach the UI as `error.message`: the exact failure class
    // todo 298 fixed on the error branch, on the opposite branch.
    let data: AuthResponse;
    try {
      data = await response.json();
      // The shape check belongs INSIDE the guard, not after it. A body that
      // parses but isn't an AuthResponse (a proxy returning literal `null`,
      // an envelope rename) would otherwise reach `data.user` below: `null`
      // throws a raw TypeError that escapes to the UI — the exact class this
      // guard exists to close — and `{}` resolves with `user: undefined`,
      // caching the string "undefined" and returning success for a login that
      // leaves `isAuthenticated` false, so ProtectedLayout bounces straight
      // back to /login with nothing shown.
      if (!data?.user) throw new SyntaxError('login body is not an AuthResponse');
    } catch (parseError) {
      logger.error('[authService] Unreadable login success response', {
        status: response.status,
        error: parseError,
      });
      throw new Error("Login succeeded but the response couldn't be read. Please try again.", {
        cause: parseError,
      });
    }

    // Store user in sessionStorage (cleared on tab close - more secure than localStorage)
    sessionStorage.setItem('user', JSON.stringify(data.user));

    return data.user;
  } catch (error) {
    logger.error('[authService] Login error', { error });
    throw error;
  }
}

/**
 * Sign up new user
 */
export async function signup(userData: SignupData): Promise<User> {
  try {
    // Get CSRF token from centralized utility (handles caching + meta tag/API fallback)
    const csrfToken = await getCsrfToken();
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Request-ID': getOrCreateRequestId(),
    };

    // Add CSRF token if available (required by Django backend)
    if (csrfToken) {
      headers['X-CSRFToken'] = csrfToken;
    }

    const response = await withRefreshLock(async () => {
      const answer = await fetch(`${API_ORIGIN}/api/v1/auth/register/`, {
        method: 'POST',
        headers,
        credentials: 'include', // Include cookies
        body: JSON.stringify(userData),
      });
      if (answer.ok) markSessionChange();
      return answer;
    });

    if (!response.ok) {
      let errorData: Record<string, unknown>;
      try {
        errorData = await response.json();
      } catch {
        throw new Error(`Signup failed with status ${response.status}`);
      }

      logger.error('[authService] Signup failed:', { status: response.status, error: errorData });

      // Canonical: {message: "..."} | DRF detail: {detail: "..."} | DRF field validation: {field: ["msg"]}
      const message =
        (typeof errorData.message === 'string' && errorData.message) ||
        (typeof errorData.detail === 'string' && errorData.detail) ||
        Object.values(errorData)
          .flatMap((v) => (Array.isArray(v) ? v : [v]))
          .find((v): v is string => typeof v === 'string') ||
        `Signup failed with status ${response.status}`;

      throw new Error(message);
    }

    // Same success-path guard as login() (todo 310).
    let data: AuthResponse;
    try {
      data = await response.json();
      // The shape check belongs INSIDE the guard, not after it. A body that
      // parses but isn't an AuthResponse (a proxy returning literal `null`,
      // an envelope rename) would otherwise reach `data.user` below: `null`
      // throws a raw TypeError that escapes to the UI — the exact class this
      // guard exists to close — and `{}` resolves with `user: undefined`,
      // caching the string "undefined" and returning success for a login that
      // leaves `isAuthenticated` false, so ProtectedLayout bounces straight
      // back to /login with nothing shown.
      if (!data?.user) throw new SyntaxError('signup body is not an AuthResponse');
    } catch (parseError) {
      logger.error('[authService] Unreadable signup success response', {
        status: response.status,
        error: parseError,
      });
      throw new Error("Signup succeeded but the response couldn't be read. Please try again.", {
        cause: parseError,
      });
    }

    // Store user in sessionStorage (cleared on tab close - more secure than localStorage)
    sessionStorage.setItem('user', JSON.stringify(data.user));

    return data.user;
  } catch (error) {
    logger.error('[authService] Signup error', { error });
    throw error;
  }
}

/** The server ends the session by its refresh token; the access token may be old. */
async function postLogout(): Promise<Response> {
  // Get CSRF token from centralized utility (handles caching + meta tag/API fallback)
  const csrfToken = await getCsrfToken();
  const headers: Record<string, string> = {
    'X-Request-ID': getOrCreateRequestId(),
  };

  // Add CSRF token if available (required by Django backend)
  if (csrfToken) {
    headers['X-CSRFToken'] = csrfToken;
  }

  return fetch(`${API_ORIGIN}/api/v1/auth/logout/`, {
    method: 'POST',
    headers,
    credentials: 'include', // Include cookies
  });
}

/**
 * Logout current user
 * Clears cookie and sessionStorage
 */
export async function logout(): Promise<void> {
  // Before the session ends: the server unsubscribe needs it. A shared browser
  // must not keep showing this account's notifications (PR #852 review).
  await releaseBrowserPushOnLogout();
  try {
    const response = await withRefreshLock(() => postLogout().finally(markSessionChange));

    if (!response.ok) {
      logger.warn('[authService] Logout API failed, clearing local state anyway');
    }

    // Always clear sessionStorage regardless of API response
    sessionStorage.removeItem('user');
    clearAllDrafts();
    rescanTracker.forget();
    coverUploads.forget();
  } catch (error) {
    logger.error('[authService] Logout error', { error });
    // Still clear sessionStorage even if API fails
    sessionStorage.removeItem('user');
    clearAllDrafts();
    rescanTracker.forget();
    coverUploads.forget();
    throw error;
  }
}

/**
 * Who the server says is signed in: the user, or null for nobody, which only a
 * 401 says. Anything else is `unknown`: no answer, a 5xx, a 429, or a 200 that
 * cannot be read or is no user (todo 310). None of those means "signed out",
 * and taking it for that would throw away what the member is writing.
 */
async function askCurrentUser(): Promise<User | null | 'unknown'> {
  try {
    const response = await fetch(`${API_ORIGIN}/api/v1/auth/user/`, {
      method: 'GET',
      headers: {
        'X-Request-ID': getOrCreateRequestId(),
      },
      credentials: 'include', // Include cookies
    });
    if (response.status === 401) return null;
    if (!response.ok) {
      logger.warn('[authService] Current user unavailable', { status: response.status });
      return 'unknown';
    }
    try {
      const data: User = await response.json();
      if (!data?.id) throw new SyntaxError('current-user body is not a user object');
      return data;
    } catch (parseError) {
      logger.error('[authService] Unreadable current-user response', {
        status: response.status,
        error: parseError,
      });
      return 'unknown';
    }
  } catch (error) {
    logger.error('[authService] Get current user error', { error });
    return 'unknown';
  }
}

/**
 * Get current user from backend
 * Used to verify authentication status on app load and when the tab gets focus.
 *
 * The user in sessionStorage is the one this tab knows. With one known, a 401 may
 * only mean that the access token has expired, so the session is renewed and the
 * question asked once more. Null is given only when the session is really over;
 * while nothing is known about it, the known user is.
 */
export async function getCurrentUser(): Promise<User | null> {
  const known = sessionStorage.getItem('user');
  // A login or logout since the question was sent is newer than its answer.
  const isOld = () => sessionStorage.getItem('user') !== known;
  const renewedBefore = renewals;
  let answer = await askCurrentUser();
  if (answer === null && known && !isOld()) {
    // A refresh that landed while the question was out has renewed it already.
    const outcome = renewals === renewedBefore ? await refreshSession() : 'ok';
    if (outcome === 'ok') answer = await askCurrentUser();
    else if (outcome === 'unavailable') answer = 'unknown';
  }

  if (answer === 'unknown' || isOld()) return getStoredUser();
  if (answer) sessionStorage.setItem('user', JSON.stringify(answer));
  else sessionStorage.removeItem('user');
  return answer;
}

/**
 * Get user from sessionStorage (synchronous)
 * Used for initial state on app load
 */
export function getStoredUser(): User | null {
  try {
    const storedUser = sessionStorage.getItem('user');
    return storedUser ? JSON.parse(storedUser) : null;
  } catch (error) {
    logger.error('[authService] Error parsing stored user', { error });
    return null;
  }
}

/**
 * What a refresh attempt learned about the session (todo 706, audit M18).
 *
 * - `ok`: new tokens are in the cookies.
 * - `unauthorized`: the server refused the refresh token (400 missing, 401
 *   invalid or already rotated). The session is over.
 * - `unavailable`: a network error, any other status (a 5xx, a 429, the 503
 *   `TOKEN_BLACKLIST_FAILED`) or no answer in time. Nothing is known about the session, so callers
 *   must not log the user out on it.
 */
export type RefreshOutcome = 'ok' | 'unauthorized' | 'unavailable';

/**
 * One refresh at a time across every tab of this origin (todo 706, M18).
 *
 * The backend rotates the refresh token and blacklists the old one
 * (`ROTATE_REFRESH_TOKENS` + `BLACKLIST_AFTER_ROTATION`). Two tabs, or the
 * timer and the live-socket reconnect in one tab, that send the same refresh
 * cookie at once: the first rotates it and the second gets 401 for a session
 * that is still good. Browsers align background tabs' timers, and waking a
 * laptop fires every tab's overdue timer together, so this overlap is common.
 * Holding a Web Lock until the response has landed means the next caller's
 * request carries the cookie the previous one set.
 */
const REFRESH_LOCK_NAME = 'houseplant-md:token-refresh';

/**
 * How long getting a CSRF token may take before the refresh is skipped. The
 * deadline covers only the step before the POST is sent: the POST itself is
 * never aborted, because the server may already have rotated (and blacklisted)
 * the old refresh token, and dropping that response would log the user out.
 */
const CSRF_TIMEOUT_MS = 15_000;

const CSRF_TIMED_OUT = Symbol('csrf-timed-out');

/** What `promise` gives, or `late` when that takes longer than `ms`. It goes on. */
async function within<T, L>(promise: Promise<T>, ms: number, late: L): Promise<T | L> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<L>((resolve) => {
    timer = setTimeout(() => resolve(late), ms);
  });
  try {
    return await Promise.race([promise, deadline]);
  } finally {
    clearTimeout(timer);
  }
}

async function postRefresh(csrfRetried = false): Promise<RefreshOutcome> {
  try {
    // Get CSRF token from centralized utility (handles caching + meta tag/API fallback).
    // A hung CSRF fetch must not hold the cross-tab lock: give up before sending.
    const csrfToken = await within(getCsrfToken(), CSRF_TIMEOUT_MS, CSRF_TIMED_OUT);
    if (csrfToken === CSRF_TIMED_OUT) {
      logger.warn('[authService] CSRF token timed out; skipping this refresh');
      return 'unavailable';
    }
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Request-ID': getOrCreateRequestId(),
    };

    // Add CSRF token (required by backend)
    if (csrfToken) {
      headers['X-CSRFToken'] = csrfToken;
    }

    const response = await fetch(`${API_ORIGIN}/api/v1/auth/token/refresh/`, {
      method: 'POST',
      headers,
      credentials: 'include', // Include cookies (refresh token)
    });

    if (!response.ok) {
      logger.warn('[authService] Token refresh failed', { status: response.status });
      if (response.status === 403) {
        // A CSRF refusal: the cached token may be stale (another tab rotated it).
        // Retry once with a fresh token; a second 403 ends the session, as main did.
        if (!csrfRetried) {
          clearCsrfToken();
          return postRefresh(true);
        }
        return 'unauthorized';
      }
      // 428: the account must accept a changed policy, which the sign-in page
      // asks for. Ending the session sends the person there (todo 701).
      return [400, 401, 428].includes(response.status) ? 'unauthorized' : 'unavailable';
    }

    // Token successfully refreshed (new tokens set in httpOnly cookies)
    logger.info('[authService] Access token refreshed successfully');
    return 'ok';
  } catch (error) {
    logger.error('[authService] Token refresh error', { error });
    return 'unavailable';
  }
}

/**
 * How long anyone waits for a refresh: its callers for the answer, a login or
 * logout for the lock. The refresh itself goes on (see CSRF_TIMEOUT_MS).
 */
const REFRESH_WAIT_MS = 10_000;

/**
 * Changed by every login and logout, in any tab. A refresh sent before one and
 * answered after it is about a session that is no longer the one in use.
 */
const SESSION_MARK = 'houseplant-md:session-change';
function markSessionChange(): void {
  try {
    localStorage.setItem(SESSION_MARK, `${Date.now()}-${Math.random()}`);
  } catch (error) {
    // Full or blocked storage must not fail a login the server has accepted.
    logger.warn('[authService] Session change not marked', { error });
  }
}
function sessionMark(): string | null {
  try {
    return localStorage.getItem(SESSION_MARK);
  } catch {
    return null;
  }
}

/** How many refreshes this tab has seen succeed. */
let renewals = 0;

async function refreshOnce(): Promise<RefreshOutcome> {
  const mark = sessionMark();
  const outcome = await postRefresh();
  if (sessionMark() === mark) {
    if (outcome === 'ok') renewals += 1;
    return outcome;
  }
  if (outcome !== 'ok') return 'unavailable';
  // Its cookies have put the old session back, so that is ended again. After a
  // newer login they have replaced the new one: signed out is the safe end.
  await postLogout().catch(() => undefined);
  return 'unauthorized';
}

async function refreshWithLock(): Promise<RefreshOutcome> {
  const locks = typeof navigator !== 'undefined' ? navigator.locks : undefined;
  if (!locks?.request) return refreshOnce();
  // Older browsers with Web Locks have no `timeout`: only the callers give up there.
  const signal = AbortSignal.timeout?.(REFRESH_WAIT_MS);
  try {
    return await locks.request(REFRESH_LOCK_NAME, { signal }, () => refreshOnce());
  } catch (error) {
    // Another tab's refresh has no answer yet. One without the lock could send
    // the same refresh token, which the server takes for theft.
    if (signal?.aborted) return 'unavailable';
    // The lock itself failed (e.g. a sandboxed or opaque origin): refresh anyway.
    logger.warn('[authService] Refresh lock unavailable, refreshing without it', { error });
    return refreshOnce();
  }
}

let underWay: Promise<RefreshOutcome> | null = null;

/**
 * Refresh the JWT access token from the refresh cookie, one at a time across
 * tabs. Browsers without the Web Locks API (and jsdom) refresh directly.
 *
 * Callers in one tab share the refresh under way (the timer, a focus, the live
 * socket), also one that has hung: the server may have used its token already.
 */
export function refreshSession(): Promise<RefreshOutcome> {
  underWay ??= refreshWithLock().finally(() => {
    underWay = null;
  });
  return within(underWay, REFRESH_WAIT_MS, 'unavailable' as const);
}

/**
 * Sends a login or logout when no tab is refreshing: a refresh that is answered
 * later would put the old session's cookies back. `work` must not call
 * `refreshSession()`, which waits for the same lock.
 */
async function withRefreshLock<T>(work: () => Promise<T>): Promise<T> {
  const locks = typeof navigator !== 'undefined' ? navigator.locks : undefined;
  if (!locks?.request) return work();
  let started = false;
  try {
    return await locks.request(
      REFRESH_LOCK_NAME,
      { signal: AbortSignal.timeout(REFRESH_WAIT_MS) },
      () => {
        started = true;
        return work();
      }
    );
  } catch (error) {
    if (started) throw error;
    logger.warn('[authService] Refresh lock unavailable, going ahead without it', { error });
    return work();
  }
}

/**
 * Refresh JWT access token using refresh token from cookie
 * SECURITY: Implements OWASP-compliant short access token lifetime (15 minutes)
 * Must be called every 10 minutes to prevent token expiration
 *
 * @returns true if refresh succeeded, false otherwise. Callers that decide
 *   whether to log out use `refreshSession()`, which tells a refused token
 *   from a network error.
 */
export async function refreshAccessToken(): Promise<boolean> {
  return (await refreshSession()) === 'ok';
}

/**
 * Begin Google OAuth sign-in.
 *
 * Asks the backend for the Google authorization URL; the caller redirects the
 * browser to it. `credentials: 'include'` is REQUIRED: the backend stores the
 * OAuth `state` (CSRF guard) in the Django session, so the `sessionid` cookie
 * must round-trip to the callback for state validation to pass. In prod this
 * is a cross-site cookie, which the browser only stores when the backend sets
 * `SESSION_COOKIE_SAMESITE=None; Secure` (see todo 240).
 *
 * Endpoint is unversioned (`/api/auth/oauth/...`), not `/api/v1/...`.
 */
export async function getGoogleOAuthUrl({
  acceptedTerms = false,
}: { acceptedTerms?: boolean } = {}): Promise<string> {
  // Only the sign-up page passes this; the backend counts exactly "1".
  const query = acceptedTerms ? '?accepted_terms=1' : '';
  const response = await fetch(`${API_ORIGIN}/api/auth/oauth/google/login/${query}`, {
    method: 'GET',
    headers: {
      'X-Request-ID': getOrCreateRequestId(),
    },
    credentials: 'include', // session cookie carries the OAuth state
  });

  if (!response.ok) {
    let message = 'Google sign-in is currently unavailable. Please try again later.';
    try {
      const data = await response.json();
      if (typeof data?.error === 'string' && data.error) {
        message = data.error;
      }
    } catch {
      // Non-JSON error body — keep the default message.
    }
    logger.error('[authService] Google OAuth init failed', { status: response.status });
    throw new Error(message);
  }

  const data: { oauth_url?: unknown } = await response.json();
  if (typeof data.oauth_url !== 'string' || !data.oauth_url) {
    throw new Error('Google sign-in is currently unavailable. Please try again later.');
  }

  // Follow only a URL on Google's own origin (todo 706, audit L10): the
  // backend builds it on https://accounts.google.com (oauth_views.py), and the
  // caller hands it straight to window.location.assign. An exact origin
  // comparison, never a prefix test: `https://accounts.google.com.evil.com`
  // and `https://accounts.google.com@evil.com` both start with the right text.
  if (!isGoogleOAuthUrl(data.oauth_url)) {
    logger.error('[authService] Refusing an OAuth URL outside Google', {
      origin: urlOrigin(data.oauth_url),
    });
    throw new Error('Google sign-in is currently unavailable. Please try again later.');
  }

  return data.oauth_url;
}

/** A failed OAuth finish call; `code` is the backend's machine-readable reason. */
export class OAuthFinishError extends Error {
  readonly code: string | undefined;
  readonly status: number;

  constructor(code: string | undefined, status: number, message: string) {
    super(message);
    this.name = 'OAuthFinishError';
    this.code = code;
    this.status = status;
  }
}

/**
 * Create the account for a Google sign-up that arrived without consent.
 * The consent box was ticked to get here, so the body always carries true.
 * On success the backend sets the JWT cookies; the caller refreshes the user.
 */
export async function finishOAuthSignup(): Promise<void> {
  const csrfToken = await getCsrfToken();
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    'X-Request-ID': getOrCreateRequestId(),
  };
  if (csrfToken) {
    headers['X-CSRFToken'] = csrfToken;
  }

  const response = await fetch(`${API_ORIGIN}/api/v1/auth/oauth/finish/`, {
    method: 'POST',
    headers,
    credentials: 'include',
    body: JSON.stringify({ accepted_terms: true }),
  });

  if (!response.ok) {
    let code: string | undefined;
    let message = `Sign-up could not be finished (status ${response.status}).`;
    try {
      const data = await response.json();
      if (typeof data?.code === 'string') code = data.code;
      if (typeof data?.error === 'string' && data.error) message = data.error;
    } catch {
      // Non-JSON body — keep the status-based message.
    }
    logger.error('[authService] OAuth finish failed', { status: response.status, code });
    throw new OAuthFinishError(code, response.status, message);
  }
}
