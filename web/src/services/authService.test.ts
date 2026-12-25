/**
 * Authentication Service Tests
 *
 * Comprehensive tests for auth service covering:
 * - Login flow with CSRF protection
 * - Registration with validation
 * - Logout and session cleanup
 * - Current user fetching
 * - Error handling and network failures
 *
 * Priority: P1 - CRITICAL (Authentication is core to application security)
 * Coverage Target: 100% branch coverage
 * Estimated Test Count: 18 tests
 */

import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import {
  login,
  PolicyConsentRequiredError,
  signup,
  logout,
  getCurrentUser,
  getStoredUser,
  getGoogleOAuthUrl,
  finishOAuthSignup,
  refreshSession,
  refreshAccessToken,
  OAuthFinishError,
} from './authService';
import { clearCsrfToken } from '../utils/csrf';
import { clearAllDrafts } from '../utils/forumDrafts';
import { releaseBrowserPushOnLogout } from './pushService';
import { rescanTracker } from './rescanTracker';
import { coverUploads } from '../utils/eventCover';
import type { User, LoginCredentials, SignupData, AuthResponse } from '../types/auth';

// Mock logger to prevent console noise in tests
vi.mock('../utils/forumDrafts', () => ({ clearAllDrafts: vi.fn() }));
vi.mock('../utils/eventCover', () => ({ coverUploads: { forget: vi.fn() } }));
vi.mock('./rescanTracker', () => ({ rescanTracker: { forget: vi.fn() } }));
vi.mock('./pushService', () => ({ releaseBrowserPushOnLogout: vi.fn(async () => undefined) }));
vi.mock('../utils/logger', () => ({
  logger: {
    info: vi.fn(),
    warn: vi.fn(),
    error: vi.fn(),
    debug: vi.fn(),
  },
}));

describe('authService', () => {
  // Test fixtures
  const mockUser: User = {
    id: 1,
    email: 'test@example.com',
    username: 'testuser',
    name: 'Test User',
    display_name: 'TestUser',
    trust_level: 'basic',
    date_joined: '2025-01-01T00:00:00Z',
    is_active: true,
    is_staff: false,
    is_moderator: false,
  };

  const mockLoginCredentials: LoginCredentials = {
    email: 'test@example.com',
    password: 'testpassword123',
  };

  const mockSignupData: SignupData = {
    username: 'testuser',
    first_name: 'Test',
    last_name: 'User',
    email: 'test@example.com',
    password: 'testpassword123',
    accepted_terms: true,
  };

  const mockAuthResponse: AuthResponse = {
    user: mockUser,
  };

  // Mock implementations
  let fetchMock: ReturnType<typeof vi.fn>;
  let sessionStorageMock: {
    getItem: ReturnType<typeof vi.fn>;
    setItem: ReturnType<typeof vi.fn>;
    removeItem: ReturnType<typeof vi.fn>;
    clear: ReturnType<typeof vi.fn>;
  };
  let documentCookieMock: string;

  beforeEach(() => {
    // Mock fetch
    fetchMock = vi.fn();
    global.fetch = fetchMock as unknown as typeof fetch;

    // Mock sessionStorage
    sessionStorageMock = {
      getItem: vi.fn(),
      setItem: vi.fn(),
      removeItem: vi.fn(),
      clear: vi.fn(),
    };
    Object.defineProperty(window, 'sessionStorage', {
      value: sessionStorageMock,
      writable: true,
    });

    // Mock document.cookie
    documentCookieMock = 'csrftoken=test-csrf-token';
    Object.defineProperty(document, 'cookie', {
      get: () => documentCookieMock,
      set: (value: string) => {
        documentCookieMock = value;
      },
      configurable: true,
    });

    clearCsrfToken();
    document.head.querySelector('meta[name="csrf-token"]')?.remove();
    const csrfMeta = document.createElement('meta');
    csrfMeta.setAttribute('name', 'csrf-token');
    csrfMeta.setAttribute('content', 'test-csrf-token');
    document.head.appendChild(csrfMeta);

    // Clear all mocks
    vi.clearAllMocks();
  });

  afterEach(() => {
    clearCsrfToken();
    document.head.querySelector('meta[name="csrf-token"]')?.remove();
    vi.restoreAllMocks();
  });

  // ============================================================================
  // LOGIN TESTS
  // ============================================================================

  describe('login', () => {
    // Todo 701: the 428 for an account that must accept the current policy
    // version is its own error type, so the login page can ask and resend.
    it('throws PolicyConsentRequiredError on 428 policy_update_required', async () => {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 428,
        json: async () => ({
          error: 'The policies have changed.',
          code: 'policy_update_required',
        }),
      });

      const attempt = login(mockLoginCredentials);

      await expect(attempt).rejects.toBeInstanceOf(PolicyConsentRequiredError);
      await expect(attempt).rejects.toThrow('The policies have changed.');
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    it('succeeds when localStorage is full or blocked, and so does a refresh after it', async () => {
      const blocked = () => {
        throw new DOMException('no storage', 'QuotaExceededError');
      };
      const original = Object.getOwnPropertyDescriptor(window, 'localStorage')!;
      Object.defineProperty(window, 'localStorage', {
        value: { getItem: blocked, setItem: blocked },
        configurable: true,
      });
      try {
        fetchMock.mockResolvedValue({ ok: true, status: 200, json: async () => mockAuthResponse });

        await expect(login(mockLoginCredentials)).resolves.toEqual(mockUser);
        await expect(refreshSession()).resolves.toBe('ok');
      } finally {
        Object.defineProperty(window, 'localStorage', original);
      }
    });

    it('should authenticate with valid credentials', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      const result = await login(mockLoginCredentials);

      // Assert
      expect(result).toEqual(mockUser);
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/auth/login/'),
        expect.objectContaining({
          method: 'POST',
          headers: expect.objectContaining({
            'Content-Type': 'application/json',
            'X-CSRFToken': 'test-csrf-token',
            'X-Request-ID': expect.any(String),
          }),
          credentials: 'include',
          body: JSON.stringify(mockLoginCredentials),
        })
      );
      expect(sessionStorageMock.setItem).toHaveBeenCalledWith('user', JSON.stringify(mockUser));
    });

    it('should fetch CSRF token if not present in cookie', async () => {
      // Arrange
      documentCookieMock = ''; // No CSRF token
      document.head.querySelector('meta[name="csrf-token"]')?.remove();
      clearCsrfToken();

      // Mock CSRF fetch
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ csrfToken: 'fetched-csrf-token' }),
      });

      // Mock login
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      await login(mockLoginCredentials);

      // Assert
      expect(fetchMock).toHaveBeenCalledTimes(2);
      expect(fetchMock).toHaveBeenNthCalledWith(
        1,
        expect.stringContaining('/api/csrf/'),
        expect.objectContaining({
          method: 'GET',
          credentials: 'include',
        })
      );
    });

    it('should handle invalid credentials (401)', async () => {
      // Arrange — matches apps.users.views.create_error_response's real shape:
      // every login failure branch, including this one, sets `errors.detail`.
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 401,
        json: async () => ({
          message: 'Invalid credentials',
          errors: { detail: 'Username or password is incorrect' },
        }),
      });

      // Act & Assert — the nested detail (the field-level, actionable copy)
      // is preferred over the terse top-level message.
      await expect(login(mockLoginCredentials)).rejects.toThrow(
        'Username or password is incorrect'
      );
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.any(String));
    });

    it('should fall back to the top-level message when errors.detail is absent', async () => {
      // Arrange — a non-standard/older error shape without the nested detail.
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 401,
        json: async () => ({ message: 'Invalid email or password' }),
      });

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow('Invalid email or password');
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.any(String));
    });

    it('should handle network errors with retry logic', async () => {
      // Arrange
      fetchMock.mockRejectedValueOnce(new Error('Network error'));

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow('Network error');
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.any(String));
    });

    it('should include CSRF token in request headers', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      await login(mockLoginCredentials);

      // Assert
      const fetchCall = fetchMock.mock.calls[0];
      const headers = fetchCall[1].headers;
      expect(headers['X-CSRFToken']).toBe('test-csrf-token');
    });

    it('should handle missing error message gracefully', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 500,
        json: async () => ({}), // No message
      });

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow('Login failed');
    });

    // todo 298: a blocked CSRF cookie (Safari/incognito third-party-cookie
    // blocking) gets Django's HTML 403 page, not JSON. response.json() then
    // throws a parse exception whose message ("Unexpected token '<'" in
    // Chrome, "The string did not match the expected pattern" in Safari) must
    // never reach the UI — this is the live prod repro (2026-08-13).
    it('should show a friendly cookie message for a non-JSON 403 (blocked CSRF cookie)', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 403,
        json: async () => {
          // A real SyntaxError, matching what response.json() throws — see the
          // malformed-200 tests below and docs/rules/testing.md.
          throw new SyntaxError('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON');
        },
      });

      // Act & Assert
      const err = await login(mockLoginCredentials).catch((e) => e);
      expect(err).toBeInstanceOf(Error);
      expect(err.message).not.toMatch(/unexpected token|did not match the expected pattern/i);
      expect(err.message).toContain('private window or Safari');
    });

    it('should fall back to a status-coded message for a non-403 non-JSON error', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 502,
        json: async () => {
          throw new Error('Invalid JSON');
        },
      });

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow('Login failed with status 502');
    });

    // todo 310: the mirror image of the 298 fix above — a 200 whose body is
    // not JSON (an HTML interstitial from a proxy/CDN, a truncated response).
    // The raw SyntaxError must not reach the UI through the outer catch.
    it('should show a friendly message for a malformed 200 body, not the parse error', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        status: 200,
        json: async () => {
          // A REAL SyntaxError — what response.json() actually throws. A
          // hand-rolled `new Error(...)` passes against a narrowed catch and a
          // bare one alike, so it cannot tell the two apart.
          throw new SyntaxError('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON');
        },
      });

      // Act & Assert
      const err = await login(mockLoginCredentials).catch((e) => e);
      expect(err).toBeInstanceOf(Error);
      expect(err.message).not.toMatch(/unexpected token|did not match the expected pattern/i);
      expect(err.message).toBe(
        "Login succeeded but the response couldn't be read. Please try again."
      );
      // Nothing was cached from a body we could not read. Scoped to the
      // 'user' key: getOrCreateRequestId() also writes to sessionStorage on
      // every request, so a bare not.toHaveBeenCalled() asserts the wrong thing.
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    // Review finding 3. A 200 that PARSES but isn't an AuthResponse — a proxy
    // returning literal `null`, an envelope rename, API version skew. The
    // `data.user` deref used to sit OUTSIDE the guard, so this escaped it.
    it('should reject a 200 that parses to null rather than throw a raw TypeError', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => null });

      // Act & Assert — unguarded this is "Cannot read properties of null
      // (reading 'user')" rendered on the form, the exact class todo 310 closes.
      const err = await login(mockLoginCredentials).catch((e) => e);
      expect(err).toBeInstanceOf(Error);
      expect(err.message).not.toMatch(/cannot read propert/i);
      expect(err.message).toBe(
        "Login succeeded but the response couldn't be read. Please try again."
      );
    });

    // The silent-loop case: `{}` throws nothing, so unguarded this RESOLVES
    // with `user: undefined`, caches the string "undefined", and reports
    // success for a login that leaves isAuthenticated false — ProtectedLayout
    // then bounces straight back to /login with no error shown.
    it('should reject a 200 whose body has no user key instead of resolving', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => ({}) });

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow(
        "Login succeeded but the response couldn't be read. Please try again."
      );
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    it('should prefer the nested errors.detail (retry-hint copy) over the terse top-level message', async () => {
      // Arrange — matches apps.users.views.create_error_response's real shape
      // for account lockout: {message: "Account locked", errors: {detail: "..."}}
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 429,
        json: async () => ({
          message: 'Account locked',
          errors: {
            detail:
              'Too many failed login attempts. Your account has been temporarily locked for security. Check your email for details.',
          },
        }),
      });

      // Act & Assert
      await expect(login(mockLoginCredentials)).rejects.toThrow('Too many failed login attempts');
    });
  });

  // ============================================================================
  // SIGNUP TESTS
  // ============================================================================

  describe('signup', () => {
    it('should create new user account', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      const result = await signup(mockSignupData);

      // Assert
      expect(result).toEqual(mockUser);
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/auth/register/'),
        expect.objectContaining({
          method: 'POST',
          headers: expect.objectContaining({
            'Content-Type': 'application/json',
            'X-CSRFToken': 'test-csrf-token',
            'X-Request-ID': expect.any(String),
          }),
          credentials: 'include',
          body: JSON.stringify(mockSignupData),
        })
      );
      expect(sessionStorageMock.setItem).toHaveBeenCalledWith('user', JSON.stringify(mockUser));
    });

    it('sends accepted_terms as a JSON boolean true, not a string', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => mockAuthResponse });
      await signup(mockSignupData);
      const init = fetchMock.mock.calls[0][1];
      expect(init.headers['Content-Type']).toBe('application/json');
      expect(JSON.parse(init.body).accepted_terms).toBe(true);
    });

    it('should validate CSRF token is present', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      await signup(mockSignupData);

      // Assert
      const fetchCall = fetchMock.mock.calls[0];
      const headers = fetchCall[1].headers;
      expect(headers['X-CSRFToken']).toBe('test-csrf-token');
    });

    it('should handle duplicate email error (409)', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 409,
        json: async () => ({ message: 'Email already exists' }),
      });

      // Act & Assert
      await expect(signup(mockSignupData)).rejects.toThrow('Email already exists');
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.any(String));
    });

    it('should handle validation errors (400)', async () => {
      // Arrange
      const validationError = {
        error: true,
        message: 'Password must be at least 8 characters',
      };
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 400,
        json: async () => validationError,
      });

      // Act & Assert
      await expect(signup(mockSignupData)).rejects.toThrow(
        'Password must be at least 8 characters'
      );
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.any(String));
    });

    it('should handle non-JSON error responses', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 500,
        json: async () => {
          throw new Error('Invalid JSON');
        },
      });

      // Act & Assert
      await expect(signup(mockSignupData)).rejects.toThrow('Signup failed with status 500');
    });

    // todo 310 — same shape as login()'s malformed-200 case.
    it('should show a friendly message for a malformed 200 body, not the parse error', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        status: 200,
        json: async () => {
          // A REAL SyntaxError — what response.json() actually throws. A
          // hand-rolled `new Error(...)` passes against a narrowed catch and a
          // bare one alike, so it cannot tell the two apart.
          throw new SyntaxError('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON');
        },
      });

      // Act & Assert
      const err = await signup(mockSignupData).catch((e) => e);
      expect(err).toBeInstanceOf(Error);
      expect(err.message).not.toMatch(/unexpected token|did not match the expected pattern/i);
      expect(err.message).toBe(
        "Signup succeeded but the response couldn't be read. Please try again."
      );
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    // Review finding 3. A 200 that PARSES but isn't an AuthResponse — a proxy
    // returning literal `null`, an envelope rename, API version skew. The
    // `data.user` deref used to sit OUTSIDE the guard, so this escaped it.
    it('should reject a 200 that parses to null rather than throw a raw TypeError', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => null });

      // Act & Assert — unguarded this is "Cannot read properties of null
      // (reading 'user')" rendered on the form, the exact class todo 310 closes.
      const err = await signup(mockSignupData).catch((e) => e);
      expect(err).toBeInstanceOf(Error);
      expect(err.message).not.toMatch(/cannot read propert/i);
      expect(err.message).toBe(
        "Signup succeeded but the response couldn't be read. Please try again."
      );
    });

    // The silent-loop case: `{}` throws nothing, so unguarded this RESOLVES
    // with `user: undefined`, caches the string "undefined", and reports
    // success for a login that leaves isAuthenticated false — ProtectedLayout
    // then bounces straight back to /login with no error shown.
    it('should reject a 200 whose body has no user key instead of resolving', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => ({}) });

      // Act & Assert
      await expect(signup(mockSignupData)).rejects.toThrow(
        "Signup succeeded but the response couldn't be read. Please try again."
      );
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    it('should fetch CSRF token if not present', async () => {
      // Arrange
      documentCookieMock = ''; // No CSRF token
      document.head.querySelector('meta[name="csrf-token"]')?.remove();
      clearCsrfToken();

      // Mock CSRF fetch
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ csrfToken: 'fetched-csrf-token' }),
      });

      // Mock signup
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockAuthResponse,
      });

      // Act
      await signup(mockSignupData);

      // Assert
      expect(fetchMock).toHaveBeenCalledTimes(2);
      expect(fetchMock).toHaveBeenNthCalledWith(
        1,
        expect.stringContaining('/api/csrf/'),
        expect.any(Object)
      );
    });
  });

  // ============================================================================
  // LOGOUT TESTS
  // ============================================================================

  describe('logout', () => {
    it('releases browser push BEFORE the session ends (PR #852 review)', async () => {
      // A shared browser must not keep showing the leaving account's
      // notifications, and the server unsubscribe needs the session.
      const order: string[] = [];
      vi.mocked(releaseBrowserPushOnLogout).mockImplementationOnce(async () => {
        order.push('release');
      });
      fetchMock.mockImplementationOnce(async () => {
        order.push('logout');
        return { ok: true, json: async () => ({}) };
      });

      await logout();

      expect(order).toEqual(['release', 'logout']);
    });

    it('should clear sessionStorage and call logout endpoint', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ success: true }),
      });

      // Act
      await logout();

      // Assert
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/auth/logout/'),
        expect.objectContaining({
          method: 'POST',
          headers: expect.objectContaining({
            'X-CSRFToken': 'test-csrf-token',
            'X-Request-ID': expect.any(String),
          }),
          credentials: 'include',
        })
      );
      expect(sessionStorageMock.removeItem).toHaveBeenCalledWith('user');
    });

    it('should clear sessionStorage even if API fails', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 500,
      });

      // Act
      await logout();

      // Assert
      expect(sessionStorageMock.removeItem).toHaveBeenCalledWith('user');
    });

    it('forgets the tracked re-scan, its held photos and stored job (success and failure)', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ success: true }) });
      await logout();
      expect(rescanTracker.forget).toHaveBeenCalledTimes(1);
      expect(rescanTracker.forget).toHaveBeenCalledWith();

      vi.mocked(rescanTracker.forget).mockClear();
      fetchMock.mockRejectedValueOnce(new Error('network'));
      await expect(logout()).rejects.toThrow();
      expect(rescanTracker.forget).toHaveBeenCalledTimes(1);
    });

    it('forgets an event photo not sent yet, whether or not the API answers', async () => {
      vi.mocked(coverUploads.forget).mockClear();
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({}) });
      await logout();
      expect(coverUploads.forget).toHaveBeenCalledTimes(1);
      fetchMock.mockRejectedValueOnce(new Error('Network error'));
      await expect(logout()).rejects.toThrow();
      expect(coverUploads.forget).toHaveBeenCalledTimes(2);
    });

    it('drops every composer draft so the next account in this tab never sees them (audit L4)', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ success: true }) });

      await logout();

      expect(clearAllDrafts).toHaveBeenCalledTimes(1);
    });

    it('should clear sessionStorage even on network error', async () => {
      // Arrange
      fetchMock.mockRejectedValueOnce(new Error('Network error'));

      // Act & Assert
      await expect(logout()).rejects.toThrow('Network error');
      expect(sessionStorageMock.removeItem).toHaveBeenCalledWith('user');
    });
  });

  // ============================================================================
  // GET CURRENT USER TESTS
  // ============================================================================

  describe('getCurrentUser', () => {
    it('should fetch user profile with valid authentication', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockUser,
      });

      // Act
      const result = await getCurrentUser();

      // Assert
      expect(result).toEqual(mockUser);
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/auth/user/'),
        expect.objectContaining({
          method: 'GET',
          credentials: 'include',
        })
      );
      expect(sessionStorageMock.setItem).toHaveBeenCalledWith('user', JSON.stringify(mockUser));
    });

    it('should return null and clear sessionStorage if not authenticated (401)', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 401,
      });

      // Act
      const result = await getCurrentUser();

      // Assert
      expect(result).toBeNull();
      expect(sessionStorageMock.removeItem).toHaveBeenCalledWith('user');
    });

    it('should fallback to sessionStorage on network error', async () => {
      // Arrange
      fetchMock.mockRejectedValueOnce(new Error('Network error'));
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? JSON.stringify(mockUser) : null
      );

      // Act
      const result = await getCurrentUser();

      // Assert
      expect(result).toEqual(mockUser);
      expect(sessionStorageMock.getItem).toHaveBeenCalledWith('user');
    });

    it('should return null if sessionStorage fallback is empty', async () => {
      // Arrange
      fetchMock.mockRejectedValueOnce(new Error('Network error'));
      sessionStorageMock.getItem.mockReturnValueOnce(null);

      // Act
      const result = await getCurrentUser();

      // Assert
      expect(result).toBeNull();
    });

    // todo 310, corrected after code review. An unreadable 200 means we learned
    // NOTHING about the identity — not that the viewer is logged out. Returning
    // null would assert the latter, and NewThreadPage/ThreadDetailPage compute
    // `drifted = (current?.id ?? null) !== actingUserId` AFTER a write already
    // succeeded (todo 297), so it would show "Your session changed while
    // replying — you were signed out." for a session that never changed, and
    // then really sign them out. The last known user is the honest answer.
    it('should return the last known user on an unreadable 200, so drift detection stays quiet', async () => {
      // Arrange
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? JSON.stringify(mockUser) : null
      );
      fetchMock.mockResolvedValueOnce({
        ok: true,
        status: 200,
        json: async () => {
          // A REAL SyntaxError, which is what response.json() actually throws
          // — a hand-rolled `new Error(...)` would pass against a narrowed
          // catch and a bare one alike, so it cannot tell them apart.
          throw new SyntaxError('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON');
        },
      });

      // Act
      const result = await getCurrentUser();

      // Assert — same id the caller was acting as, so `drifted` is false.
      expect(result).toEqual(mockUser);
      expect(sessionStorageMock.removeItem).not.toHaveBeenCalledWith('user');
      // Nothing unreadable was written back over the cache.
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    // A body that parses but isn't a user object is the same "cannot read"
    // case — caching it would put a non-user under the 'user' key.
    it('should treat a 200 that parses to null as unreadable, not as a logout', async () => {
      // Arrange
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? JSON.stringify(mockUser) : null
      );
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => null });

      // Act
      const result = await getCurrentUser();

      // Assert
      expect(result).toEqual(mockUser);
      expect(sessionStorageMock.setItem).not.toHaveBeenCalledWith('user', expect.anything());
    });

    // The genuine "server says you are not authenticated" signal must still
    // clear and return null — otherwise the above would have neutered it.
    it('should still clear the cache and return null on a real 401', async () => {
      // Arrange
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? JSON.stringify(mockUser) : null
      );
      // Neither the access token nor the refresh token is good any more.
      fetchMock.mockResolvedValue({ ok: false, status: 401 });

      // Act & Assert
      await expect(getCurrentUser()).resolves.toBeNull();
      expect(sessionStorageMock.removeItem).toHaveBeenCalledWith('user');
    });

    it('should return null rather than throw when the sessionStorage fallback holds corrupt JSON', async () => {
      // Arrange
      fetchMock.mockRejectedValueOnce(new Error('Network error'));
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? '{not valid json' : null
      );

      // Act & Assert — resolves, never rejects
      await expect(getCurrentUser()).resolves.toBeNull();
    });
  });

  describe('a session that may still be renewed', () => {
    const other: User = { ...mockUser, id: 2, username: 'other' };
    const originalLocks = Object.getOwnPropertyDescriptor(navigator, 'locks');
    let stored: string | null;
    /** Answers by address, in order; the last one repeats. */
    let answers: Record<'user' | 'refresh' | 'logout' | 'login', unknown[]>;
    const ok = (body: unknown = {}) => ({ ok: true, status: 200, json: async () => body });
    const no = (status: number) => ({ ok: false, status, json: async () => ({}) });
    const paths = {
      user: '/auth/user/',
      refresh: '/auth/token/refresh/',
      logout: '/auth/logout/',
      login: '/auth/login/',
    };
    const calls = (name: keyof typeof paths) =>
      fetchMock.mock.calls.filter(([url]) => String(url).includes(paths[name])).length;

    beforeEach(() => {
      stored = JSON.stringify(mockUser);
      sessionStorageMock.getItem.mockImplementation((key: string) =>
        key === 'user' ? stored : null
      );
      sessionStorageMock.setItem.mockImplementation((key: string, value: string) => {
        if (key === 'user') stored = value;
      });
      sessionStorageMock.removeItem.mockImplementation((key: string) => {
        if (key === 'user') stored = null;
      });
      answers = { user: [no(401)], refresh: [ok()], logout: [ok()], login: [ok()] };
      fetchMock.mockImplementation(async (url: unknown) => {
        const name = (Object.keys(paths) as (keyof typeof paths)[]).find((one) =>
          String(url).includes(paths[one])
        )!;
        const answer = answers[name].length > 1 ? answers[name].shift() : answers[name][0];
        return typeof answer === 'function' ? answer() : answer;
      });
    });
    afterEach(() => {
      if (originalLocks) Object.defineProperty(navigator, 'locks', originalLocks);
      else delete (navigator as { locks?: unknown }).locks;
    });

    it.each([403, 429, 500, 503])('a %i says nothing about it: the user stays', async (status) => {
      answers.user = [no(status)];
      await expect(getCurrentUser()).resolves.toEqual(mockUser);
      expect(stored).not.toBeNull();
      expect(calls('refresh')).toBe(0);
    });

    it('a 401 is renewed once, then asked again', async () => {
      answers.user = [no(401), ok(mockUser)];
      await expect(getCurrentUser()).resolves.toEqual(mockUser);
      expect(calls('refresh')).toBe(1);
      expect(calls('user')).toBe(2);
    });

    it('gives the account the renewed session belongs to', async () => {
      answers.user = [no(401), ok(other)];
      await expect(getCurrentUser()).resolves.toEqual(other);
      expect(stored).toBe(JSON.stringify(other));
    });

    it('a second 401 after a good refresh ends it, with no second refresh', async () => {
      await expect(getCurrentUser()).resolves.toBeNull();
      expect(stored).toBeNull();
      expect(calls('refresh')).toBe(1);
    });

    it('a refused refresh ends it', async () => {
      answers.refresh = [no(401)];
      await expect(getCurrentUser()).resolves.toBeNull();
      expect(stored).toBeNull();
      expect(calls('user')).toBe(1);
    });

    it.each([429, 503])('a refresh that answers %i keeps the user', async (status) => {
      answers.refresh = [no(status)];
      await expect(getCurrentUser()).resolves.toEqual(mockUser);
      expect(stored).not.toBeNull();
    });

    it('a visitor who is not signed in causes no refresh', async () => {
      stored = null;
      await expect(getCurrentUser()).resolves.toBeNull();
      expect(calls('refresh')).toBe(0);
      expect(calls('user')).toBe(1);
    });

    it('two questions at once share one refresh', async () => {
      answers.user = [no(401), no(401), ok(mockUser)];
      const both = await Promise.all([getCurrentUser(), getCurrentUser()]);
      expect(both).toEqual([mockUser, mockUser]);
      expect(calls('refresh')).toBe(1);
    });

    it.each([
      ['a 200', () => ok(mockUser)],
      ['a 401', () => no(401)],
      ['a 503', () => no(503)],
    ])('%s from before a logout does not undo it', async (_, answer) => {
      let send!: () => void;
      answers.user = [() => new Promise((resolve) => (send = () => resolve(answer())))];
      answers.refresh = [no(400)];
      const slow = getCurrentUser();
      await logout();
      send();
      await expect(slow).resolves.toBeNull();
      expect(stored).toBeNull();
      expect(calls('refresh')).toBe(0);
    });

    it.each([
      ['a 200', () => ok(mockUser)],
      ['a 401', () => no(401)],
    ])('%s from before a newer login does not replace it', async (_, answer) => {
      let send!: () => void;
      answers.user = [() => new Promise((resolve) => (send = () => resolve(answer())))];
      answers.refresh = [no(401)];
      answers.login = [ok({ user: other })];
      const slow = getCurrentUser();
      await login(mockLoginCredentials);
      send();
      await expect(slow).resolves.toEqual(other);
      expect(stored).toBe(JSON.stringify(other));
      expect(calls('refresh')).toBe(0);
    });

    it('a logout is sent once and spends no refresh, whatever the answer', async () => {
      answers.logout = [no(401)];
      await logout();
      expect(calls('logout')).toBe(1);
      expect(calls('refresh')).toBe(0);
      expect(stored).toBeNull();
    });

    it('the timer and a focus on waking share one refresh', async () => {
      answers.user = [no(401), ok(mockUser)];
      const [outcome, user] = await Promise.all([refreshSession(), getCurrentUser()]);
      expect([outcome, user]).toEqual(['ok', mockUser]);
      expect(calls('refresh')).toBe(1);
    });

    it('a 401 from before a refresh that has since landed needs no other', async () => {
      let send!: () => void;
      answers.user = [
        () => new Promise((resolve) => (send = () => resolve(no(401)))),
        ok(mockUser),
      ];
      const asking = getCurrentUser();
      await expect(refreshSession()).resolves.toBe('ok');
      send();
      await expect(asking).resolves.toEqual(mockUser);
      expect(calls('refresh')).toBe(1);
    });

    describe('with no answer to a refresh', () => {
      let answer!: (response: unknown) => void;
      const settle = () => vi.advanceTimersByTimeAsync(0);
      beforeEach(() => {
        vi.useFakeTimers();
        answers.refresh = [() => new Promise((resolve) => (answer = resolve))];
      });
      afterEach(() => {
        vi.useRealTimers();
      });

      it('keeps the user after 10 s, and sends no second one while it hangs', async () => {
        const asking = getCurrentUser();
        await vi.advanceTimersByTimeAsync(10_000);
        await expect(asking).resolves.toEqual(mockUser);
        const again = refreshSession();
        await vi.advanceTimersByTimeAsync(10_000);
        await expect(again).resolves.toBe('unavailable');
        expect(calls('refresh')).toBe(1);

        answer(ok());
        await settle();
        const next = refreshSession();
        await settle();
        expect(calls('refresh')).toBe(2);
        answer(ok());
        await expect(next).resolves.toBe('ok');
      });

      it('a logout is sent again when its cookies come after it', async () => {
        void refreshSession();
        await settle();
        await logout();
        expect(calls('logout')).toBe(1);
        answer(ok());
        await settle();
        expect(calls('logout')).toBe(2);
        expect(stored).toBeNull();
      });

      it('also after a logout in another tab', async () => {
        const refreshing = refreshSession();
        await settle();
        vi.resetModules();
        const otherTab = await import('./authService');
        await otherTab.logout();
        answer(ok());
        await settle();
        expect(calls('logout')).toBe(2);
        await expect(refreshing).resolves.toBe('unauthorized');
      });

      it('its cookies after a newer login end in a logout, not in the old account', async () => {
        const refreshing = refreshSession();
        await settle();
        answers.login = [ok({ user: other })];
        await login(mockLoginCredentials);
        answer(ok());
        await expect(refreshing).resolves.toBe('unauthorized');
        expect(calls('logout')).toBe(1);
      });

      it('a refusal that comes after a newer login says nothing about it', async () => {
        const refreshing = refreshSession();
        await settle();
        answers.login = [ok({ user: other })];
        await login(mockLoginCredentials);
        answer(no(401));
        await expect(refreshing).resolves.toBe('unavailable');
        expect(calls('logout')).toBe(0);
        expect(stored).toBe(JSON.stringify(other));
      });
    });

    it('refreshes under the lock in a browser without AbortSignal.timeout', async () => {
      const timeout = Object.getOwnPropertyDescriptor(AbortSignal, 'timeout')!;
      const request = vi.fn((_name: string, ...rest: unknown[]) =>
        (rest.at(-1) as () => Promise<unknown>)()
      );
      Object.defineProperty(navigator, 'locks', { value: { request }, configurable: true });
      delete (AbortSignal as { timeout?: unknown }).timeout;
      try {
        await expect(refreshSession()).resolves.toBe('ok');
      } finally {
        Object.defineProperty(AbortSignal, 'timeout', timeout);
      }
      expect(request).toHaveBeenCalledTimes(1);
      expect(calls('refresh')).toBe(1);
    });

    it('a wait for the lock that is too long sends nothing', async () => {
      const waited = new AbortController();
      vi.spyOn(AbortSignal, 'timeout').mockReturnValue(waited.signal);
      const request = (_name: string, options: { signal?: AbortSignal }) =>
        new Promise((_, reject) =>
          options.signal?.addEventListener('abort', () => reject(options.signal!.reason))
        );
      Object.defineProperty(navigator, 'locks', { value: { request }, configurable: true });
      const waiting = refreshSession();
      waited.abort(new DOMException('waited too long', 'TimeoutError'));
      await expect(waiting).resolves.toBe('unavailable');
      expect(calls('refresh')).toBe(0);
    });

    it.each([
      ['logout', () => logout()],
      ['login', () => login(mockLoginCredentials)],
    ] as const)(
      'a %s waits for a refresh under way, whose cookies would undo it',
      async (name, act) => {
        let last: Promise<unknown> = Promise.resolve();
        const request = (_name: string, ...rest: unknown[]) => {
          const run = last.then(rest.at(-1) as () => Promise<unknown>);
          last = run.catch(() => undefined);
          return run;
        };
        Object.defineProperty(navigator, 'locks', { value: { request }, configurable: true });
        let send!: () => void;
        answers.refresh = [() => new Promise((resolve) => (send = () => resolve(ok())))];
        answers.login = [ok({ user: other })];
        const refreshing = refreshSession();
        const acting = act();
        await vi.waitFor(() => expect(calls('refresh')).toBe(1));
        await new Promise((resolve) => setTimeout(resolve, 5));
        expect(calls(name)).toBe(0);
        send();
        await Promise.all([refreshing, acting]);
        expect(calls(name)).toBe(1);
      }
    );

    it('a logout goes ahead when the lock is not to be had', async () => {
      const request = () => Promise.reject(new DOMException('waited too long', 'TimeoutError'));
      Object.defineProperty(navigator, 'locks', { value: { request }, configurable: true });
      await logout();
      expect(calls('logout')).toBe(1);
    });
  });

  // ============================================================================
  // GET STORED USER TESTS (Synchronous)
  // ============================================================================

  describe('getStoredUser', () => {
    it('should return user from sessionStorage', () => {
      // Arrange
      sessionStorageMock.getItem.mockReturnValueOnce(JSON.stringify(mockUser));

      // Act
      const result = getStoredUser();

      // Assert
      expect(result).toEqual(mockUser);
      expect(sessionStorageMock.getItem).toHaveBeenCalledWith('user');
    });

    it('should return null if sessionStorage is empty', () => {
      // Arrange
      sessionStorageMock.getItem.mockReturnValueOnce(null);

      // Act
      const result = getStoredUser();

      // Assert
      expect(result).toBeNull();
    });

    it('should handle invalid JSON gracefully', () => {
      // Arrange
      sessionStorageMock.getItem.mockReturnValueOnce('invalid-json');

      // Act
      const result = getStoredUser();

      // Assert
      expect(result).toBeNull();
    });
  });

  // ============================================================================
  // GOOGLE OAUTH TESTS
  // ============================================================================

  describe('getGoogleOAuthUrl', () => {
    it('returns the backend-provided oauth_url and sends cookies', async () => {
      // Arrange
      const oauthUrl = 'https://accounts.google.com/o/oauth2/v2/auth?client_id=abc&state=xyz';
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ oauth_url: oauthUrl, provider: 'google' }),
      });

      // Act
      const result = await getGoogleOAuthUrl();

      // Assert
      expect(result).toBe(oauthUrl);
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/auth/oauth/google/login/'),
        expect.objectContaining({
          method: 'GET',
          credentials: 'include', // session cookie carries the OAuth state
        })
      );
    });

    it('throws the backend error message on a non-OK response', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 503,
        json: async () => ({ error: 'Google OAuth not configured' }),
      });

      // Act & Assert
      await expect(getGoogleOAuthUrl()).rejects.toThrow('Google OAuth not configured');
    });

    it('throws when the response omits oauth_url', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ provider: 'google' }),
      });

      // Act & Assert
      await expect(getGoogleOAuthUrl()).rejects.toThrow(/unavailable/i);
    });

    it('falls back to the default message when a non-OK body is not JSON', async () => {
      // Arrange
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 502,
        json: async () => {
          throw new Error('not json');
        },
      });

      // Act & Assert
      await expect(getGoogleOAuthUrl()).rejects.toThrow(/unavailable/i);
    });

    it('appends ?accepted_terms=1 only when acceptedTerms is true', async () => {
      fetchMock.mockResolvedValue({
        ok: true,
        json: async () => ({ oauth_url: 'https://accounts.google.com/x' }),
      });
      await getGoogleOAuthUrl({ acceptedTerms: true });
      expect(fetchMock.mock.calls[0][0]).toMatch(
        /\/api\/auth\/oauth\/google\/login\/\?accepted_terms=1$/
      );
      await getGoogleOAuthUrl();
      expect(fetchMock.mock.calls[1][0]).toMatch(/\/api\/auth\/oauth\/google\/login\/$/);
      await getGoogleOAuthUrl({ acceptedTerms: false });
      expect(fetchMock.mock.calls[2][0]).toMatch(/\/api\/auth\/oauth\/google\/login\/$/);
    });
  });

  describe('finishOAuthSignup', () => {
    it('posts JSON accepted_terms true with CSRF and cookies', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ success: true }) });
      await expect(finishOAuthSignup()).resolves.toBeUndefined();
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/auth/oauth/finish/'),
        expect.objectContaining({
          method: 'POST',
          credentials: 'include',
          headers: expect.objectContaining({
            'Content-Type': 'application/json',
            'X-CSRFToken': 'test-csrf-token',
          }),
          body: JSON.stringify({ accepted_terms: true }),
        })
      );
    });

    it.each([
      [400, 'signup_expired'],
      [400, 'signup_failed'],
      [428, 'consent_required'],
    ])('throws OAuthFinishError carrying the %s %s code', async (status, code) => {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status,
        json: async () => ({ error: 'Nope', code }),
      });
      const err = await finishOAuthSignup().catch((e) => e);
      expect(err).toBeInstanceOf(OAuthFinishError);
      expect(err.code).toBe(code);
      expect(err.status).toBe(status);
      expect(err.message).toBe('Nope');
    });

    it('keeps the status on a non-JSON error body', async () => {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 429,
        json: async () => {
          throw new Error('not json');
        },
      });
      const err = await finishOAuthSignup().catch((e) => e);
      expect(err).toBeInstanceOf(OAuthFinishError);
      expect(err.status).toBe(429);
      expect(err.code).toBeUndefined();
    });
  });

  // ============================================================================
  // L10: OAUTH URL ORIGIN (todo 706)
  // ============================================================================

  describe('getGoogleOAuthUrl origin check (todo 706 L10)', () => {
    const refused = [
      'https://evil.example/o/oauth2/v2/auth',
      'https://accounts.google.com.evil.com/o/oauth2/v2/auth',
      'https://accounts.google.com@evil.com/o/oauth2/v2/auth',
      'http://accounts.google.com/o/oauth2/v2/auth',
      'https://accounts.google.com:8443/o/oauth2/v2/auth',
      'https://github.com/login/oauth/authorize?client_id=x',
      '//accounts.google.com/o/oauth2/v2/auth',
      '/api/auth/oauth/google/callback/',
      'javascript:alert(1)',
      'not a url',
    ];

    it.each(refused)('refuses to return %s', async (oauthUrl) => {
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ oauth_url: oauthUrl }) });
      await expect(getGoogleOAuthUrl()).rejects.toThrow(/unavailable/i);
    });

    it('returns a URL on https://accounts.google.com', async () => {
      const oauthUrl = 'https://accounts.google.com/o/oauth2/v2/auth?client_id=abc&state=xyz';
      fetchMock.mockResolvedValueOnce({ ok: true, json: async () => ({ oauth_url: oauthUrl }) });
      await expect(getGoogleOAuthUrl()).resolves.toBe(oauthUrl);
    });
  });

  // ============================================================================
  // M18: TOKEN REFRESH ACROSS TABS (todo 706)
  // ============================================================================

  describe('refreshSession (todo 706 M18)', () => {
    const originalLocks = Object.getOwnPropertyDescriptor(navigator, 'locks');

    afterEach(() => {
      if (originalLocks) Object.defineProperty(navigator, 'locks', originalLocks);
      else delete (navigator as { locks?: unknown }).locks;
    });

    /** An in-memory Web Locks manager: exclusive locks, FIFO, like the browser's. */
    function installFakeLocks() {
      const queues = new Map<string, Promise<unknown>>();
      const names: string[] = [];
      const locks = {
        request: (name: string, ...rest: unknown[]) => {
          const callback = rest.at(-1) as () => Promise<unknown>;
          names.push(name);
          const previous = queues.get(name) ?? Promise.resolve();
          const run = previous.then(callback, callback);
          queues.set(
            name,
            run.catch(() => undefined)
          );
          return run;
        },
      };
      Object.defineProperty(navigator, 'locks', { value: locks, configurable: true });
      return names;
    }

    /**
     * The backend's refresh endpoint as the race sees it: the cookie jar is
     * shared by every tab, each request carries the refresh cookie the jar held
     * when it was SENT, and a used token is blacklisted (ROTATE_REFRESH_TOKENS +
     * BLACKLIST_AFTER_ROTATION), so presenting it again answers 401. The
     * backend half is proved against the real view in
     * backend/apps/users/tests/test_refresh_rotation_race.py.
     */
    function rotatingServer() {
      let jar = 'refresh-0';
      let issued = 0;
      const used = new Set<string>();
      let inFlight = 0;
      let maxInFlight = 0;
      fetchMock.mockImplementation(async () => {
        const sent = jar;
        inFlight += 1;
        maxInFlight = Math.max(maxInFlight, inFlight);
        await new Promise((resolve) => setTimeout(resolve, 5));
        inFlight -= 1;
        if (used.has(sent)) return { ok: false, status: 401, json: async () => ({}) };
        used.add(sent);
        issued += 1;
        jar = `refresh-${issued}`;
        return { ok: true, status: 200, json: async () => ({}) };
      });
      return { maxInFlight: () => maxInFlight };
    }

    /** `refreshSession` of a tab of its own: tabs share cookies, not modules. */
    async function tab() {
      vi.resetModules();
      return (await import('./authService')).refreshSession;
    }

    it('reproduces the race without a lock: one of two overlapping tabs is refused', async () => {
      delete (navigator as { locks?: unknown }).locks;
      rotatingServer();
      const tabs = [await tab(), await tab()];

      const outcomes = await Promise.all(tabs.map((refresh) => refresh()));

      expect(outcomes.sort()).toEqual(['ok', 'unauthorized']);
    });

    it('the fix: with Web Locks, two tabs refreshing at once both keep the session', async () => {
      const names = installFakeLocks();
      const server = rotatingServer();

      const tabs = [await tab(), await tab(), await tab()];

      const outcomes = await Promise.all(tabs.map((refresh) => refresh()));

      expect(outcomes).toEqual(['ok', 'ok', 'ok']);
      expect(server.maxInFlight()).toBe(1);
      expect(new Set(names)).toEqual(new Set(['houseplant-md:token-refresh']));
    });

    it('refreshAccessToken goes through the same lock (the live socket calls it)', async () => {
      installFakeLocks();
      const server = rotatingServer();

      const results = await Promise.all([refreshAccessToken(), refreshSession()]);

      expect(results).toEqual([true, 'ok']);
      expect(server.maxInFlight()).toBe(1);
    });

    it.each([
      [401, 'unauthorized'],
      [400, 'unauthorized'],
      [428, 'unauthorized'],
      [500, 'unavailable'],
      [502, 'unavailable'],
      [503, 'unavailable'],
      [429, 'unavailable'],
    ])('a %i from refresh is %s', async (status, outcome) => {
      fetchMock.mockResolvedValueOnce({ ok: false, status, json: async () => ({}) });
      await expect(refreshSession()).resolves.toBe(outcome);
    });

    it('a 403 clears the CSRF cache and retries once; the retry decides', async () => {
      fetchMock
        .mockResolvedValueOnce({ ok: false, status: 403, json: async () => ({}) })
        .mockResolvedValueOnce({ ok: true, status: 200, json: async () => ({}) });
      await expect(refreshSession()).resolves.toBe('ok');
      const refreshCalls = fetchMock.mock.calls.filter(([url]) =>
        String(url).includes('/auth/token/refresh/')
      );
      expect(refreshCalls).toHaveLength(2);
    });

    it('a 403 twice in a row ends the session (unauthorized), as on main', async () => {
      fetchMock.mockResolvedValue({ ok: false, status: 403, json: async () => ({}) });
      await expect(refreshSession()).resolves.toBe('unauthorized');
    });

    it('never aborts the refresh POST: a slow rotation still lands', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => ({}) });
      await expect(refreshSession()).resolves.toBe('ok');
      const call = fetchMock.mock.calls.find(([url]) =>
        String(url).includes('/auth/token/refresh/')
      );
      expect((call?.[1] as RequestInit | undefined)?.signal).toBeUndefined();
    });

    it('a hung CSRF fetch releases the lock after 15 s without sending the refresh', async () => {
      const names = installFakeLocks();
      // No meta tag and an empty cache, as in production: getCsrfToken fetches /api/csrf/.
      document.head.querySelector('meta[name="csrf-token"]')?.remove();
      clearCsrfToken();
      vi.useFakeTimers();
      try {
        fetchMock.mockImplementation((url: unknown) =>
          String(url).includes('/auth/token/refresh/')
            ? Promise.resolve({ ok: true, status: 200, json: async () => ({}) })
            : new Promise(() => {})
        );
        const first = refreshSession();
        await vi.advanceTimersByTimeAsync(15_000);
        await expect(first).resolves.toBe('unavailable');
        expect(
          fetchMock.mock.calls.some(([url]) => String(url).includes('/auth/token/refresh/'))
        ).toBe(false);
        expect(names).toContain('houseplant-md:token-refresh');
      } finally {
        vi.useRealTimers();
      }
    });

    it('a network error is unavailable, not a logout', async () => {
      fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'));
      await expect(refreshSession()).resolves.toBe('unavailable');
    });

    it('refreshes anyway when the lock itself fails', async () => {
      Object.defineProperty(navigator, 'locks', {
        value: { request: () => Promise.reject(new DOMException('denied', 'SecurityError')) },
        configurable: true,
      });
      fetchMock.mockResolvedValueOnce({ ok: true, status: 200, json: async () => ({}) });
      await expect(refreshSession()).resolves.toBe('ok');
    });
  });
});
