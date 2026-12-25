/**
 * AuthContext Tests
 *
 * Tests for authentication context provider.
 * Priority: Phase 1 - Critical security component (authentication logic).
 */

import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { renderHook, waitFor, act } from '@testing-library/react';
import { AuthProvider, useAuth, AuthErrorCode } from './AuthContext';
import * as authService from '../services/authService';
import * as forumService from '../services/forumService';
import { releaseBrowserPushOnLogout } from '../services/pushService';
import { coverUploads } from '../utils/eventCover';
import type { User, LoginCredentials, SignupData } from '../types/auth';

// Mock the auth service
vi.mock('../services/authService');

// clearLocalSession releases browser push (it must never touch the real one).
vi.mock('../services/pushService', () => ({
  releaseBrowserPushOnLogout: vi.fn(async () => undefined),
}));

// Mock logger to avoid console noise during tests
vi.mock('../utils/logger', () => ({
  logger: {
    error: vi.fn(),
    warn: vi.fn(),
    info: vi.fn(),
  },
}));

describe('AuthContext', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  describe('Per-account API capability latches (todo 275 code review)', () => {
    it('clears the compose-assist latch when the identity changes', async () => {
      // The latch caches "this ACCOUNT is not premium" for the session. Without
      // this, a non-premium user who clicks AI assist (403 → latched), then logs
      // out and back in as a premium account in the same SPA session, keeps a
      // permanently disabled button the server would now allow — only a hard
      // reload recovered.
      const first: User = { id: 1, email: 'basic@example.com', name: 'Basic' };
      const second: User = { id: 2, email: 'premium@example.com', name: 'Premium' };
      vi.mocked(authService.getStoredUser).mockReturnValue(first);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(first);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(first));

      // Simulate the 403 that latches the flag for account #1.
      forumService.markComposeAssistUnavailable();
      expect(forumService.isComposeAssistUnavailable()).toBe(true);
      // Same account-scoped fact for the thread-summary button (todo 414).
      forumService.markTopicSummaryUnavailable();
      expect(forumService.isTopicSummaryUnavailable()).toBe(true);

      vi.mocked(authService.login).mockResolvedValue(second);
      await act(async () => {
        await result.current.login({
          email: 'premium@example.com',
          password: 'x',
        } as LoginCredentials);
      });

      await waitFor(() => expect(result.current.user).toEqual(second));
      expect(forumService.isComposeAssistUnavailable()).toBe(false);
      expect(forumService.isTopicSummaryUnavailable()).toBe(false);
    });

    it('clears every capability latch, plant-care included, through its wrapper on identity change (todo 554)', async () => {
      // The plant-care latch is the anonymous visitor's 401 that signing in
      // must clear; the test above never marked it.
      const latches = [
        [forumService.markComposeAssistUnavailable, forumService.isComposeAssistUnavailable],
        [forumService.markPlantCareAskUnavailable, forumService.isPlantCareAskUnavailable],
        [forumService.markTopicSummaryUnavailable, forumService.isTopicSummaryUnavailable],
      ] as const;
      const visitor: User = { id: 3, email: 'visitor@example.com', name: 'Visitor' };
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.isLoading).toBe(false));
      for (const [mark, is] of latches) {
        mark();
        expect(is()).toBe(true);
      }

      vi.mocked(authService.login).mockResolvedValue(visitor);
      await act(async () => {
        await result.current.login({
          email: 'visitor@example.com',
          password: 'x',
        } as LoginCredentials);
      });

      await waitFor(() => expect(result.current.user).toEqual(visitor));
      for (const [, is] of latches) {
        expect(is()).toBe(false);
      }
    });
  });

  describe('Initialization', () => {
    it('initializes with null user and loading state', () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      expect(result.current.user).toBeNull();
      expect(result.current.isLoading).toBe(true);
      expect(result.current.isAuthenticated).toBe(false);
    });

    it('loads stored user on mount', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com', name: 'Test User' };
      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      expect(result.current.user).toEqual(mockUser);
      expect(result.current.isAuthenticated).toBe(true);
    });

    it('verifies stored user with backend on mount', async () => {
      const storedUser: User = { id: 1, email: 'stored@example.com' };
      const currentUser: User = { id: 1, email: 'current@example.com', name: 'Updated' };

      vi.mocked(authService.getStoredUser).mockReturnValue(storedUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(currentUser);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      // Should use backend-verified user, not stored user
      expect(result.current.user).toEqual(currentUser);
      expect(authService.getCurrentUser).toHaveBeenCalled();
    });

    it('handles initialization error gracefully', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockRejectedValue(new Error('Network error'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      expect(result.current.user).toBeNull();
      expect(result.current.isAuthenticated).toBe(false);
    });
  });

  describe('Login', () => {
    it('successfully logs in user', async () => {
      const credentials: LoginCredentials = { email: 'test@example.com', password: 'password123' };
      const mockUser: User = { id: 1, email: 'test@example.com', name: 'Test User' };

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockResolvedValue(mockUser);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      let loginResult;
      await act(async () => {
        loginResult = await result.current.login(credentials);
      });

      expect(loginResult.success).toBe(true);
      expect(loginResult.user).toEqual(mockUser);
      expect(result.current.user).toEqual(mockUser);
      expect(result.current.isAuthenticated).toBe(true);
      expect(authService.login).toHaveBeenCalledWith(credentials);
    });

    it('handles login failure', async () => {
      const credentials: LoginCredentials = { email: 'test@example.com', password: 'wrong' };
      const error = new Error('Invalid credentials');

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue(error);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      let loginResult;
      await act(async () => {
        loginResult = await result.current.login(credentials);
      });

      expect(loginResult.success).toBe(false);
      expect(loginResult.error?.message).toBe('Invalid credentials');
      expect(loginResult.error?.code).toBe(AuthErrorCode.INVALID_CREDENTIALS);
      expect(result.current.user).toBeNull();
      expect(result.current.error?.message).toBe('Invalid credentials');
      expect(result.current.error?.code).toBe(AuthErrorCode.INVALID_CREDENTIALS);
      expect(result.current.isAuthenticated).toBe(false);
    });

    it('sets loading state during login', async () => {
      const credentials: LoginCredentials = { email: 'test@example.com', password: 'password123' };
      const mockUser: User = { id: 1, email: 'test@example.com' };

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockImplementation(
        () => new Promise<User>((resolve) => setTimeout(() => resolve(mockUser), 100))
      );

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      act(() => {
        result.current.login(credentials);
      });

      // Should be loading during login
      expect(result.current.isLoading).toBe(true);

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });
    });

    it('clears previous error on new login attempt', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);

      // First login fails
      vi.mocked(authService.login).mockRejectedValueOnce(new Error('First error'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      // First attempt
      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'wrong' });
      });

      expect(result.current.error?.message).toBe('First error');

      // Second login succeeds
      const mockUser: User = { id: 1, email: 'test@example.com' };
      vi.mocked(authService.login).mockResolvedValueOnce(mockUser);

      // Second attempt should clear error
      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'correct' });
      });

      expect(result.current.error).toBeNull();
      expect(result.current.user).toEqual(mockUser);
    });
  });

  describe('Signup', () => {
    it('successfully signs up new user', async () => {
      const userData: SignupData = {
        username: 'newuser',
        first_name: 'New',
        last_name: 'User',
        email: 'new@example.com',
        password: 'password123',
        accepted_terms: true,
      };
      const mockUser: User = { id: 2, email: 'new@example.com', name: 'New User' };

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.signup).mockResolvedValue(mockUser);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      let signupResult;
      await act(async () => {
        signupResult = await result.current.signup(userData);
      });

      expect(signupResult.success).toBe(true);
      expect(signupResult.user).toEqual(mockUser);
      expect(result.current.user).toEqual(mockUser);
      expect(result.current.isAuthenticated).toBe(true);
      expect(authService.signup).toHaveBeenCalledWith(userData);
    });

    it('handles signup failure', async () => {
      const userData: SignupData = {
        username: 'newuser',
        first_name: 'New',
        last_name: 'User',
        email: 'existing@example.com',
        password: 'password123',
        accepted_terms: true,
      };
      const error = new Error('Email already exists');

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.signup).mockRejectedValue(error);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      let signupResult;
      await act(async () => {
        signupResult = await result.current.signup(userData);
      });

      expect(signupResult.success).toBe(false);
      expect(signupResult.error?.message).toBe('Email already exists');
      expect(signupResult.error?.code).toBe(AuthErrorCode.EMAIL_EXISTS);
      expect(result.current.user).toBeNull();
      expect(result.current.error?.message).toBe('Email already exists');
      expect(result.current.error?.code).toBe(AuthErrorCode.EMAIL_EXISTS);
    });

    it('sets loading state during signup', async () => {
      const userData: SignupData = {
        username: 'test',
        first_name: 'Test',
        last_name: 'User',
        email: 'test@example.com',
        password: 'pass',
        accepted_terms: true,
      };
      const mockUser: User = { id: 1, email: 'test@example.com' };

      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.signup).mockImplementation(
        () => new Promise<User>((resolve) => setTimeout(() => resolve(mockUser), 100))
      );

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      act(() => {
        result.current.signup(userData);
      });

      expect(result.current.isLoading).toBe(true);

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });
    });
  });

  describe('Logout', () => {
    it('successfully logs out user', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com' };

      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);
      vi.mocked(authService.logout).mockResolvedValue();

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.user).toEqual(mockUser);
      });

      await act(async () => {
        await result.current.logout();
      });

      expect(result.current.user).toBeNull();
      expect(result.current.error).toBeNull();
      expect(result.current.isAuthenticated).toBe(false);
      expect(authService.logout).toHaveBeenCalled();
    });

    it('clears user state even if logout API fails', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com' };

      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);
      vi.mocked(authService.logout).mockRejectedValue(new Error('Network error'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.user).toEqual(mockUser);
      });

      await act(async () => {
        await result.current.logout();
      });

      // Should still clear user state despite API error
      expect(result.current.user).toBeNull();
      expect(result.current.isAuthenticated).toBe(false);
    });
  });

  describe('Context Value Memoization', () => {
    it('memoizes context value to prevent unnecessary re-renders', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);

      const { result, rerender } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      const firstValue = result.current;

      // Re-render without state change
      rerender();

      // Value should be the same object (memoized)
      expect(result.current).toBe(firstValue);
    });
  });

  describe('Authentication State', () => {
    it('isAuthenticated is true when user exists', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com' };
      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isAuthenticated).toBe(true);
      });
    });

    it('isAuthenticated is false when user is null', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isAuthenticated).toBe(false);
      });
    });
  });

  describe('Error Management', () => {
    it('clearError clears error state', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue(new Error('Invalid credentials'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      // Trigger error
      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'wrong' });
      });

      expect(result.current.error).not.toBeNull();
      expect(result.current.error?.message).toBe('Invalid credentials');

      // Clear error
      act(() => {
        result.current.clearError();
      });

      expect(result.current.error).toBeNull();
    });

    it('error has correct structure with code and message', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue(new Error('Network error occurred'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'test' });
      });

      expect(result.current.error).toBeTruthy();
      expect(result.current.error?.message).toBe('Network error occurred');
      expect(result.current.error?.code).toBe(AuthErrorCode.NETWORK_ERROR);
      expect(result.current.error?.details).toBeDefined();
    });
  });

  describe('Error Categorization', () => {
    it('handles ambiguous error messages correctly (specific before general)', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      // "Invalid session" should be SESSION_EXPIRED (not INVALID_CREDENTIALS)
      vi.mocked(authService.login).mockRejectedValue(new Error('Invalid session expired'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'test' });
      });

      expect(result.current.error?.code).toBe(AuthErrorCode.SESSION_EXPIRED);
      expect(result.current.error?.message).toBe('Invalid session expired');
    });

    it('defaults to UNKNOWN for unrecognized errors', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue(new Error('Something weird happened'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'test' });
      });

      expect(result.current.error?.code).toBe(AuthErrorCode.UNKNOWN);
      expect(result.current.error?.message).toBe('Something weird happened');
    });

    it('handles non-Error objects gracefully', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue('String error');

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'test' });
      });

      expect(result.current.error?.code).toBe(AuthErrorCode.UNKNOWN);
      expect(result.current.error?.message).toBe('Login failed. Please try again.');
    });

    it('categorizes rate limit errors correctly', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockRejectedValue(new Error('Too many requests'));

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'test' });
      });

      expect(result.current.error?.code).toBe(AuthErrorCode.RATE_LIMITED);
    });
  });

  describe('Request ID Regeneration', () => {
    it('regenerates request ID on successful login', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com' };
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.login).mockResolvedValue(mockUser);

      // Mock sessionStorage
      const removeItemSpy = vi.spyOn(Storage.prototype, 'removeItem');

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.login({ email: 'test@example.com', password: 'password' });
      });

      // Should have removed request ID to force regeneration
      expect(removeItemSpy).toHaveBeenCalledWith('requestId');

      removeItemSpy.mockRestore();
    });

    it('regenerates request ID on successful signup', async () => {
      const mockUser: User = { id: 1, email: 'test@example.com' };
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      vi.mocked(authService.signup).mockResolvedValue(mockUser);

      // Mock sessionStorage
      const removeItemSpy = vi.spyOn(Storage.prototype, 'removeItem');

      const { result } = renderHook(() => useAuth(), {
        wrapper: AuthProvider,
      });

      await waitFor(() => {
        expect(result.current.isLoading).toBe(false);
      });

      await act(async () => {
        await result.current.signup({
          username: 'test',
          first_name: 'Test',
          last_name: 'User',
          email: 'test@example.com',
          password: 'password',
          accepted_terms: true,
        });
      });

      // Should have removed request ID to force regeneration
      expect(removeItemSpy).toHaveBeenCalledWith('requestId');

      removeItemSpy.mockRestore();
    });
  });

  describe('Focus identity revalidation (todo 297)', () => {
    // Live prod incident (2026-08-13): the cookie-jar identity switched in
    // another tab (re-login as a different account); the header kept
    // showing the stale user until a manual reload. These tests prove the
    // context-level fix (a Vitest/jsdom proxy for the two-tab browser
    // repro AC1 names — no browser session ran in this session; see the
    // archived todo's Work Log).
    const userA: User = { id: 1, username: 'user-a', email: 'a@example.com' };
    const userB: User = { id: 2, username: 'user-b', email: 'b@example.com' };

    it('drops composer drafts when a focus revalidation swaps to another account (audit L4)', async () => {
      const forgetPhotos = vi.spyOn(coverUploads, 'forget');
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);
      sessionStorage.setItem('forum-draft:reply:28', '<p>account A, unsent</p>');

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));
      // Mount (and a reload's stored → confirmed same identity) keeps the draft.
      expect(sessionStorage.getItem('forum-draft:reply:28')).not.toBeNull();

      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userB);
      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });

      await waitFor(() => expect(result.current.user).toEqual(userB));
      expect(sessionStorage.getItem('forum-draft:reply:28')).toBeNull();
      expect(forgetPhotos).toHaveBeenCalledTimes(1);
    });

    it('keeps composer drafts across an expired session re-entered by the same account', async () => {
      const forgetPhotos = vi.spyOn(coverUploads, 'forget');
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);
      sessionStorage.setItem('forum-draft:reply:28', '<p>still mine</p>');

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));

      // Session expired server-side: revalidation reads no user…
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(null);
      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });
      await waitFor(() => expect(result.current.user).toBeNull());
      // …then the same account logs back in. The draft was never anyone else's.
      vi.mocked(authService.login).mockResolvedValue(userA);
      await act(async () => {
        await result.current.login({ email: 'a@example.com', password: 'x' } as LoginCredentials);
      });
      await waitFor(() => expect(result.current.user).toEqual(userA));

      expect(sessionStorage.getItem('forum-draft:reply:28')).toBe('<p>still mine</p>');
      expect(forgetPhotos).not.toHaveBeenCalled();
    });

    it('updates the context when a window focus reveals a changed identity', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));

      // The cookie jar switched to user B in another tab; this tab's next
      // focus-triggered revalidation must pick it up.
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userB);
      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });

      await waitFor(() => expect(result.current.user).toEqual(userB));
    });

    it('updates the context on visibilitychange → visible, not just window focus', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));

      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userB);
      vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');
      await act(async () => {
        document.dispatchEvent(new Event('visibilitychange'));
      });

      await waitFor(() => expect(result.current.user).toEqual(userB));
    });

    it('does not revalidate on visibilitychange when the tab is hidden', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));
      vi.mocked(authService.getCurrentUser).mockClear();

      vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden');
      await act(async () => {
        document.dispatchEvent(new Event('visibilitychange'));
      });

      expect(authService.getCurrentUser).not.toHaveBeenCalled();
    });

    it('reflects a session that is over on focus, not just a different account', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(userA);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));

      // getCurrentUser() returns null only for a 401 that a refresh could not
      // mend (authService's own contract) — the focus path must pass that
      // through, not paper over it.
      vi.mocked(authService.getCurrentUser).mockResolvedValueOnce(null);
      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });

      await waitFor(() => expect(result.current.user).toBeNull());
      expect(result.current.isAuthenticated).toBe(false);
    });

    it('debounces a second focus event within 30s of the last revalidation', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(userA);

      renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(authService.getCurrentUser).toHaveBeenCalledTimes(1)); // init

      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });
      await waitFor(() => expect(authService.getCurrentUser).toHaveBeenCalledTimes(2));

      // Immediately-repeated focus (well within the 30s window) must not
      // trigger a second network round-trip.
      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });
      expect(authService.getCurrentUser).toHaveBeenCalledTimes(2);
    });

    it('does not re-render the user object when the revalidated identity is unchanged', async () => {
      vi.mocked(authService.getStoredUser).mockReturnValue(userA);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(userA);

      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(userA));
      const userRefBefore = result.current.user;

      await act(async () => {
        window.dispatchEvent(new Event('focus'));
      });

      // Same username → the reconciliation returns the PREVIOUS object
      // reference rather than the freshly-fetched one, so a memoized
      // consumer (e.g. the context value's own useMemo) doesn't re-render
      // on every alt-tab for no reason.
      expect(result.current.user).toBe(userRefBefore);
    });
  });

  describe('clearLocalSession (account deletion confirm)', () => {
    it('releases browser push and clears the user', async () => {
      const mockUser = { id: 1, username: 'leaving', email: 'leaving@example.test' } as User;
      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);
      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.user).toEqual(mockUser));

      const forgetPhotos = vi.spyOn(coverUploads, 'forget');
      act(() => result.current.clearLocalSession());
      expect(forgetPhotos).toHaveBeenCalledTimes(1);

      expect(releaseBrowserPushOnLogout).toHaveBeenCalledTimes(1);
      expect(result.current.user).toBeNull();
      expect(authService.logout).not.toHaveBeenCalled();
    });

    it('still clears the session when the push release rejects', async () => {
      vi.mocked(releaseBrowserPushOnLogout).mockRejectedValueOnce(new Error('sw gone'));
      vi.mocked(authService.getStoredUser).mockReturnValue(null);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(null);
      const { result } = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(result.current.isLoading).toBe(false));

      act(() => result.current.clearLocalSession());

      expect(result.current.user).toBeNull();
      await waitFor(() => expect(releaseBrowserPushOnLogout).toHaveBeenCalledTimes(1));
    });
  });

  describe('Automatic token refresh outcomes (todo 706 M18)', () => {
    const TEN_MINUTES = 10 * 60 * 1000;
    const mockUser: User = { id: 1, email: 'test@example.com', name: 'Test User' };

    beforeEach(() => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      vi.mocked(authService.getStoredUser).mockReturnValue(mockUser);
      vi.mocked(authService.getCurrentUser).mockResolvedValue(mockUser);
    });

    afterEach(() => {
      vi.useRealTimers();
    });

    async function renderSignedIn() {
      const view = renderHook(() => useAuth(), { wrapper: AuthProvider });
      await waitFor(() => expect(view.result.current.isLoading).toBe(false));
      expect(view.result.current.user).toEqual(mockUser);
      return view;
    }

    it('keeps the session when refresh is unavailable (network blip or 5xx)', async () => {
      vi.mocked(authService.refreshSession).mockResolvedValue('unavailable');
      const { result } = await renderSignedIn();

      await act(async () => {
        await vi.advanceTimersByTimeAsync(TEN_MINUTES);
      });

      expect(authService.refreshSession).toHaveBeenCalledTimes(1);
      expect(result.current.user).toEqual(mockUser);
      expect(result.current.error).toBeNull();
    });

    it('logs out only when the server refuses the refresh token', async () => {
      vi.mocked(authService.refreshSession).mockResolvedValue('unauthorized');
      const { result } = await renderSignedIn();

      await act(async () => {
        await vi.advanceTimersByTimeAsync(TEN_MINUTES);
      });

      expect(result.current.user).toBeNull();
      expect(result.current.error?.code).toBe(AuthErrorCode.SESSION_EXPIRED);
    });

    it('forgets the stored user as well, which a later failure would bring back', async () => {
      sessionStorage.setItem('user', JSON.stringify(mockUser));
      vi.mocked(authService.refreshSession).mockResolvedValue('unauthorized');
      await renderSignedIn();
      await act(async () => {
        await vi.advanceTimersByTimeAsync(TEN_MINUTES);
      });
      expect(sessionStorage.getItem('user')).toBeNull();
    });

    it('a refusal that comes after a newer login does not end that', async () => {
      const other: User = { id: 2, email: 'other@example.com', name: 'Other' };
      let refuse!: (outcome: 'unauthorized') => void;
      vi.mocked(authService.refreshSession).mockReturnValue(
        new Promise((resolve) => (refuse = resolve))
      );
      vi.mocked(authService.login).mockResolvedValue(other);
      const { result } = await renderSignedIn();
      await act(async () => {
        await vi.advanceTimersByTimeAsync(TEN_MINUTES);
      });
      await act(async () => {
        await result.current.login({ email: 'other@example.com', password: 'x' }); // pragma: allowlist secret
      });
      await act(async () => refuse('unauthorized'));
      expect(result.current.user).toEqual(other);
      expect(result.current.error).toBeNull();
    });
  });
});
