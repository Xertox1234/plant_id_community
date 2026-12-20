/**
 * CSRF Token Utilities (Issue #013 Fix - Django Standard Meta Tag Pattern)
 *
 * Reads CSRF token from Django-rendered meta tag instead of cookies.
 * This allows CSRF_COOKIE_HTTPONLY = True for better XSS protection.
 *
 * Security Benefits:
 * - CSRF cookie is HttpOnly (JavaScript cannot read it)
 * - Token read from meta tag (injected by Django template)
 * - XSS attacks cannot steal CSRF token from cookie
 * - Defense-in-depth: HttpOnly cookie + meta tag access
 *
 * Django Template Pattern:
 * ```django
 * <!-- templates/react_app.html -->
 * <meta name="csrf-token" content="{{ csrf_token }}">
 * ```
 *
 * Usage:
 * ```typescript
 * import { getCsrfToken } from '@/utils/csrf'
 *
 * const token = await getCsrfToken()
 * if (token) {
 *   headers['X-CSRFToken'] = token
 * }
 * ```
 */

import { logger } from './logger';
import { API_ORIGIN } from '@/config/api';

// In-memory cache for CSRF token (single source of truth)
let csrfToken: string | null = null;
/** The `/api/csrf/` GET in flight, shared so callers on a cold cache make one request. */
let inflight: Promise<string | null> | null = null;
/**
 * Bumped by every refresh and clear: a GET started before one may still
 * answer, and only a GET of the current generation may fill the cache.
 */
let generation = 0;

/**
 * Get CSRF token using Django standard meta tag pattern
 *
 * Priority:
 * 1. Meta tag (preferred - Django standard)
 * 2. API endpoint (fallback for backward compatibility)
 *
 * This is more secure than reading from cookies because:
 * 1. Allows CSRF_COOKIE_HTTPONLY = True (prevents XSS theft)
 * 2. Official Django recommendation for SPAs
 * 3. Single source of truth (no cookie parsing bugs)
 * 4. Works with Django's CSRF middleware
 *
 * @returns Promise<string | null> - CSRF token or null if not found
 *
 * @example
 * const token = await getCsrfToken()
 * // First call: Reads from meta tag or fetches from API
 * // Subsequent calls: Returns cached value
 */
export async function getCsrfToken(): Promise<string | null> {
  // Return cached token if available
  if (csrfToken) {
    return csrfToken;
  }

  // Strategy 1: Try meta tag first (Django standard pattern)
  const meta = document.querySelector('meta[name="csrf-token"]');
  if (meta) {
    csrfToken = meta.getAttribute('content');
    if (csrfToken) {
      logger.debug('[CSRF] Token loaded from meta tag');
      return csrfToken;
    }
  }

  // Strategy 2: Fallback to API endpoint (backward compatibility)
  logger.warn('[CSRF] Meta tag not found, falling back to API endpoint');
  return fetchTokenFromApi();
}

/**
 * The token, synchronously, or null when it is not known yet: the cache, then
 * the meta tag. Never fetches. For a page being torn down (`pagehide`), which
 * cannot wait for `getCsrfToken()`; warm the cache with it beforehand.
 */
export function peekCsrfToken(): string | null {
  if (csrfToken) return csrfToken;
  const content = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
  if (content) csrfToken = content;
  return csrfToken;
}

function fetchTokenFromApi(): Promise<string | null> {
  if (!inflight) {
    const request = requestToken(generation);
    inflight = request;
    // Settled: the next caller reads the cache, or asks again after a failure.
    void request.finally(() => {
      if (inflight === request) inflight = null;
    });
  }
  return inflight;
}

async function requestToken(startedIn: number): Promise<string | null> {
  try {
    const response = await fetch(`${API_ORIGIN}/api/csrf/`, {
      method: 'GET',
      credentials: 'include', // Required to receive CSRF cookie
    });

    if (!response.ok) {
      logger.error('[CSRF] Failed to fetch token from API', { status: response.status });
      return null;
    }

    const data = await response.json();
    const token: string | null = data.csrfToken || null;
    // Superseded by a refresh or a clear: answer this caller, keep the cache.
    if (startedIn !== generation) return token;
    csrfToken = token;

    logger.debug('[CSRF] Token loaded from API endpoint');
    return csrfToken;
  } catch (error) {
    logger.error('[CSRF] Error fetching token', { error });
    return null;
  }
}

/**
 * Drop the cached token and read the CURRENT one from `/api/csrf/` (audit
 * F143). For a write the server refused with "CSRF Failed": the cookie was
 * rotated since the token was cached (a login in another tab). Skips the meta
 * tag on purpose — it was rendered with the old token, so re-reading it would
 * only fail again.
 */
export async function refreshCsrfToken(): Promise<string | null> {
  csrfToken = null;
  // A GET already in flight may answer with the token being replaced.
  inflight = null;
  generation += 1;
  return fetchTokenFromApi();
}

/**
 * Clear cached CSRF token
 *
 * Call this when you receive a 403 CSRF error to force token refresh.
 *
 * Note: When using meta tag pattern, you'll need to reload the page
 * to get a new token, as meta tags are rendered server-side.
 *
 * @example
 * if (response.status === 403) {
 *   clearCsrfToken()
 *   const newToken = await getCsrfToken() // Will try meta tag again
 *   if (!newToken) {
 *     // Meta tag didn't help, reload page for new token
 *     window.location.reload()
 *   }
 * }
 */
export function clearCsrfToken(): void {
  csrfToken = null;
  inflight = null;
  generation += 1;
}

export default {
  getCsrfToken,
  peekCsrfToken,
  clearCsrfToken,
  refreshCsrfToken,
};
