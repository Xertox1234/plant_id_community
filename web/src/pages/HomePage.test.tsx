// web/src/pages/HomePage.test.tsx
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import { BrowserRouter } from 'react-router-dom';
import HomePage from './HomePage';
import { useAuth } from '../contexts/AuthContext';
import * as forumService from '../services/forumService';
import type { ForumMyStats, RecentTopic } from '../types/forum';

vi.mock('../contexts/AuthContext', () => ({ useAuth: vi.fn() }));

// HomeActivity's two feeds (todo 315). Mocked here rather than stubbing the
// component out, so the "logged-out Home issues no extra requests" assertion
// below is checking the real wiring.
vi.mock('../services/forumService');

vi.mock('../utils/logger', () => ({
  logger: { error: vi.fn(), warn: vi.fn(), info: vi.fn(), debug: vi.fn() },
}));

const mockAuth = (isAuthenticated: boolean, { id = 1, isLoading = false } = {}) =>
  ({
    user: isAuthenticated ? { id } : null,
    isAuthenticated,
    isLoading,
  }) as unknown as ReturnType<typeof useAuth>;

const myStats: ForumMyStats = {
  posts: 12,
  solutions_accepted: 3,
  identifications_shared: 7,
  streak_days: 4,
  badge_name: 'Botanist',
  badge_progress: 7,
  badge_target: 20,
  badges: [],
};

const recentTopic: RecentTopic = {
  id: 42,
  slug: 'monstera-leaf-curl',
  title: 'Monstera leaf curl',
  board: { id: 7, name: 'Care & problems', slug: 'care-problems' },
  reply_count: 3,
  last_post_at: '2026-09-01T10:00:00Z',
  is_pinned: false,
  thumbnail_url: null,
};

const renderHome = () =>
  render(
    <BrowserRouter>
      <HomePage />
    </BrowserRouter>
  );

describe('HomePage', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(useAuth).mockReturnValue(mockAuth(false));
    vi.mocked(forumService.fetchMyStats).mockResolvedValue(myStats);
    vi.mocked(forumService.fetchRecentTopics).mockResolvedValue([recentTopic]);
  });

  it('renders the hero headline and its two CTA links', () => {
    renderHome();
    expect(
      screen.getByRole('heading', { level: 1, name: /bring your plant to the clinic/i })
    ).toBeInTheDocument();

    const hero = screen.getByRole('region', { name: /bring your plant to the clinic/i });
    expect(within(hero).getByRole('link', { name: 'Identify a plant' })).toHaveAttribute(
      'href',
      '/identify'
    );
    expect(within(hero).getByRole('link', { name: 'Ask the forum' })).toHaveAttribute(
      'href',
      '/forum'
    );
    // Identify needs an account, so an anonymous visitor is told up front.
    expect(within(hero).getByText(/needs a free account/i)).toBeInTheDocument();
  });

  it('labels the example case file as an example', () => {
    renderHome();
    const card = screen.getByRole('figure');
    expect(within(card).getByText('Example')).toBeInTheDocument();
    expect(within(card).getByText('Monstera deliciosa')).toBeInTheDocument();
  });

  it('walks the visit stages, each linking to the page that does it', () => {
    renderHome();
    const visit = screen.getByRole('region', { name: /what a visit looks like/i });
    expect(within(visit).getAllByRole('listitem')).toHaveLength(4);
    expect(within(visit).getByRole('link', { name: /identify a plant/i })).toHaveAttribute(
      'href',
      '/identify'
    );
    expect(within(visit).getByRole('link', { name: /browse the forum/i })).toHaveAttribute(
      'href',
      '/forum'
    );
    expect(within(visit).getByRole('link', { name: /read the blog/i })).toHaveAttribute(
      'href',
      '/blog'
    );
    // The Name stage is the result of Intake, not a page, so it links nowhere.
    expect(within(visit).getAllByRole('link')).toHaveLength(3);
  });

  it('offers sign-up and log-in to an anonymous visitor at the end', () => {
    renderHome();
    const close = screen.getByRole('region', { name: /got a plant that needs looking at/i });
    expect(within(close).getByRole('link', { name: 'Create an account' })).toHaveAttribute(
      'href',
      '/signup'
    );
    expect(within(close).getByRole('link', { name: 'Log in' })).toHaveAttribute('href', '/login');
  });

  it('offers a signed-in visitor Identify instead of sign-up at the end', () => {
    vi.mocked(useAuth).mockReturnValue(mockAuth(true));
    renderHome();
    const close = screen.getByRole('region', { name: /got a plant that needs looking at/i });
    expect(
      within(close).queryByRole('link', { name: 'Create an account' })
    ).not.toBeInTheDocument();
    expect(within(close).getByRole('link', { name: 'Identify a plant' })).toHaveAttribute(
      'href',
      '/identify'
    );
    expect(screen.queryByText(/needs a free account/i)).not.toBeInTheDocument();
  });

  describe('activity feed (todo 315)', () => {
    it('shows the logged-in activity feed for an authenticated visitor', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      renderHome();

      expect(await screen.findByRole('heading', { name: 'Your season' })).toBeInTheDocument();
      expect(await screen.findByRole('heading', { name: 'Active now' })).toBeInTheDocument();
      expect(screen.getByRole('link', { name: /monstera leaf curl/i })).toBeInTheDocument();
      // The evergreen visit section stays for members too.
      expect(
        screen.getByRole('heading', { level: 2, name: /what a visit looks like/i })
      ).toBeInTheDocument();
    });

    it('renders no activity feed and issues no requests for an anonymous visitor', async () => {
      renderHome();

      // Give any errant effect a tick to fire before asserting the negative.
      await waitFor(() =>
        expect(
          screen.getByRole('heading', { level: 1, name: /bring your plant to the clinic/i })
        ).toBeInTheDocument()
      );
      expect(screen.queryByRole('heading', { name: 'Your season' })).not.toBeInTheDocument();
      expect(screen.queryByRole('heading', { name: 'Active now' })).not.toBeInTheDocument();
      // AC2: logged-out Home is unchanged from Canopy PR 4 — not merely
      // visually, but down to making zero extra network calls.
      expect(forumService.fetchMyStats).not.toHaveBeenCalled();
      expect(forumService.fetchRecentTopics).not.toHaveBeenCalled();
    });

    // Review finding 2. AuthProvider.initAuth seeds `user` from
    // getStoredUser() (sessionStorage) BEFORE getCurrentUser() verifies with
    // the backend, so `isAuthenticated` is briefly true for a visitor whose
    // session has already expired. Gating on `isAuthenticated` alone would
    // fire both requests and flash the previous session's stats.
    it('issues no requests while auth is still being verified', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true, { isLoading: true }));
      renderHome();

      await waitFor(() =>
        expect(
          screen.getByRole('heading', { level: 1, name: /bring your plant to the clinic/i })
        ).toBeInTheDocument()
      );
      expect(screen.queryByRole('heading', { name: 'Your season' })).not.toBeInTheDocument();
      expect(forumService.fetchMyStats).not.toHaveBeenCalled();
      expect(forumService.fetchRecentTopics).not.toHaveBeenCalled();
    });

    // Review finding 1. `isAuthenticated` is `!!user`, so it stays true across
    // an identity change (revalidateIdentity swaps the user on tab focus,
    // todo 297). Without `key={user?.id}` React reuses the HomeActivity
    // instance and its mount-once effect never refetches — the header would
    // show account B while "Your season" still showed account A's numbers.
    it('refetches when the identity changes underneath a still-authenticated session', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true, { id: 1 }));
      const { rerender } = renderHome();
      await screen.findByRole('heading', { name: 'Your season' });
      expect(forumService.fetchMyStats).toHaveBeenCalledTimes(1);

      // Same session, different account — exactly what tab-focus
      // revalidation produces.
      vi.mocked(useAuth).mockReturnValue(mockAuth(true, { id: 2 }));
      rerender(
        <BrowserRouter>
          <HomePage />
        </BrowserRouter>
      );

      await waitFor(() => expect(forumService.fetchMyStats).toHaveBeenCalledTimes(2));
      expect(forumService.fetchRecentTopics).toHaveBeenCalledTimes(2);
    });
  });
});
