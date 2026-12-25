import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { BrowserRouter } from 'react-router-dom';
import CategoryListPage from './CategoryListPage';
import { resolveBoardFilter } from '../../utils/forumBoardFilter';
import { createMockCategory, createMockForum } from '../../tests/forumUtils';
import type { Forum, ForumMyStats, EventHeroTopic } from '../../types/forum';
import * as forumService from '../../services/forumService';
import * as blogService from '../../services/blogService';
import { eventsService } from '../../services/eventsService';
import { createEventDate, createThreadEvent } from '../../tests/eventUtils';
import type { DateCard, EventPage } from '../../types/events';
import { useAuth } from '../../contexts/AuthContext';
import { logger } from '../../utils/logger';

// Mock the forumService
vi.mock('../../services/forumService');

// Defensive mock for FromTheBlogModule's rail fetch (brief Step 4). RailSlot
// portals into `#app-rail`, which doesn't exist in jsdom for this suite — so
// the module never actually mounts and this fetch is never called — but the
// mock guards against a real network call if that changes.
vi.mock('../../services/blogService');

// The next event, for the hero: none unless a test has one.
vi.mock('../../services/eventsService', () => ({ eventsService: { list: vi.fn() } }));

vi.mock('../../contexts/AuthContext', () => ({ useAuth: vi.fn() }));

// Mock logger
vi.mock('../../utils/logger', () => ({
  logger: {
    error: vi.fn(),
    warn: vi.fn(),
    info: vi.fn(),
    debug: vi.fn(),
  },
}));

/**
 * The forum home payload: boards plus the CMS welcome copy, in one response
 * (todo 278 L2 — `GET boards/` returns `{results, intro}`).
 */
function indexPayload(forums: Forum[], intro = '') {
  return { forums, intro };
}

/**
 * Helper to render CategoryListPage with Router context
 */
function renderCategoryListPage() {
  return render(
    <BrowserRouter>
      <CategoryListPage />
    </BrowserRouter>
  );
}

const mockAuth = (isAuthenticated: boolean) =>
  ({ user: isAuthenticated ? { id: 1 } : null, isAuthenticated }) as unknown as ReturnType<
    typeof useAuth
  >;

function makeEventHeroTopic(overrides: Partial<EventHeroTopic> = {}): EventHeroTopic {
  return {
    id: 42,
    slug: 'bloom-watch-2026',
    title: 'Bloom Watch 2026',
    board: { id: 7, name: 'Showcase', slug: 'showcase' },
    eyebrow: 'Community event',
    description: "Track what's flowering this season.",
    ...overrides,
  };
}

function makeMyStats(overrides: Partial<ForumMyStats> = {}): ForumMyStats {
  return {
    posts: 12,
    solutions_accepted: 3,
    identifications_shared: 7,
    streak_days: 4,
    badge_name: 'Botanist',
    badge_progress: 7,
    badge_target: 20,
    badges: [],
    ...overrides,
  };
}

describe('CategoryListPage', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    // Set fresh each test (not chained at module scope): vitest.config.ts's
    // global `mockReset: true` wipes any factory-chained mock value before
    // every test.
    vi.mocked(blogService.fetchPopularPosts).mockResolvedValue([]);
    // The module is auto-mocked; ForumCard's image goes through mediaUrl.
    vi.mocked(blogService.mediaUrl).mockImplementation((url) => url);
    // Default every test to logged-out + no recent topics; individual tests
    // override either mock to exercise the authed / event-hero paths.
    vi.mocked(useAuth).mockReturnValue(mockAuth(false));
    vi.mocked(forumService.fetchRecentTopics).mockResolvedValue([]);
    vi.mocked(forumService.fetchEventHero).mockResolvedValue({ topic: null });
    vi.mocked(eventsService.list).mockResolvedValue({ results: [], next: null });
    // Defensive mock for CommunityExpertsModule's rail fetch (Task 10), same
    // reasoning as the blogService mock above: RailSlot portals into
    // `#app-rail`, which doesn't exist in jsdom for this suite, so the module
    // never actually mounts — but this guards against a real network call
    // (or a thrown TypeError against an auto-mocked `undefined`) if that changes.
    vi.mocked(forumService.fetchExperts).mockResolvedValue([]);
  });

  it('shows loading spinner while fetching categories', () => {
    // Mock API to never resolve (stays in loading state)
    vi.spyOn(forumService, 'fetchForumIndex').mockImplementation(() => new Promise(() => {}));

    renderCategoryListPage();

    // LoadingSpinner should be visible
    expect(screen.getByRole('status')).toBeInTheDocument();
  });

  it('renders categories when API call succeeds', async () => {
    const mockCategories = [
      createMockForum({
        id: 'cat-1',
        name: 'Plant Care',
        description: 'Tips for plant care',
        thread_count: 50,
        post_count: 300,
      }),
      createMockForum({
        id: 'cat-2',
        name: 'Plant Identification',
        description: 'Help identify plants',
        thread_count: 75,
        post_count: 500,
      }),
    ];

    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(mockCategories));

    renderCategoryListPage();

    // Board names now also appear as filter-chip labels (both boards share the
    // fixture's default unmapped slug, so their chip label falls back to their
    // own name) — scope to the card heading to disambiguate from the chip.
    await waitFor(() => {
      expect(screen.getByRole('heading', { level: 3, name: 'Plant Care' })).toBeInTheDocument();
    });

    expect(screen.getByText('Tips for plant care')).toBeInTheDocument();
    expect(
      screen.getByRole('heading', { level: 3, name: 'Plant Identification' })
    ).toBeInTheDocument();
    expect(screen.getByText('Help identify plants')).toBeInTheDocument();
  });

  it('renders the hero and an accessible page heading', async () => {
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));

    renderCategoryListPage();

    // HeroCard's title renders as an h2; the page still carries exactly one
    // (sr-only) h1 for the document outline.
    await waitFor(() => {
      expect(screen.getByText('Ask the canopy')).toBeInTheDocument();
    });
    expect(screen.getByRole('heading', { level: 1, name: 'Community forum' })).toBeInTheDocument();
    expect(screen.getAllByRole('heading', { level: 1 })).toHaveLength(1);
    // H9: the route sets a descriptive document title (React 19 metadata).
    expect(document.title).toContain('Community Forum');
  });

  it('displays error message when API call fails', async () => {
    const errorMessage = 'Failed to load categories';

    vi.spyOn(forumService, 'fetchForumIndex').mockRejectedValue(new Error(errorMessage));

    renderCategoryListPage();

    await waitFor(() => {
      expect(screen.getByText(/Error loading categories/i)).toBeInTheDocument();
    });

    expect(screen.getByText(errorMessage)).toBeInTheDocument();
  });

  it('recovers via Retry after a failed load (audit H18)', async () => {
    const fetchSpy = vi
      .spyOn(forumService, 'fetchForumIndex')
      .mockRejectedValueOnce(new Error('Network error'))
      .mockResolvedValueOnce(indexPayload([createMockForum({ id: 'cat-1', name: 'Plant Care' })]));

    renderCategoryListPage();

    // First load fails → error panel with a Retry button.
    const retry = await screen.findByRole('button', { name: /retry/i });
    // Retry re-runs the fetch; the second attempt succeeds and renders content.
    await userEvent.click(retry);

    await waitFor(() => expect(screen.getByText('Plant Care')).toBeInTheDocument());
    expect(screen.queryByRole('button', { name: /retry/i })).not.toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('shows empty state when no categories exist', async () => {
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));

    renderCategoryListPage();

    await waitFor(() => {
      expect(screen.getByText('No boards yet')).toBeInTheDocument();
    });

    // Audit L2: the empty state explains what the forum is for and offers a
    // way onward, instead of reading as a broken page.
    expect(screen.getByText(/This community is just getting started/i)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /identify a plant/i })).toHaveAttribute(
      'href',
      '/identify'
    );
  });

  it('renders the CMS welcome copy as HTML (audit L2)', async () => {
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
      indexPayload([], '<p>Welcome! Please read the <a href="/rules">rules</a>.</p>')
    );

    renderCategoryListPage();

    await waitFor(() => expect(screen.getByText(/Welcome!/)).toBeInTheDocument());
    // Rendered as markup, not escaped text — the link is a real anchor.
    expect(screen.getByRole('link', { name: 'rules' })).toHaveAttribute('href', '/rules');
  });

  it('sanitizes the CMS welcome copy before rendering it', async () => {
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
      indexPayload(
        [],
        '<p>Hi</p><img src="x" onerror="window.__xss = true">' +
          '<p onclick="window.__xss = true">clickme</p>' +
          '<p><a href="javascript:window.__xss = true">link</a></p>'
      )
    );

    renderCategoryListPage();

    await waitFor(() => expect(screen.getByText('Hi')).toBeInTheDocument());
    // The backend sanitizes too; this is the second layer, and the one that
    // protects against a compromised/mis-implemented first layer.
    // Scoped to `.rich-text` (the sanitized-intro container) — the page's own
    // hero art is a legitimate `<img>` elsewhere in the DOM, so an unscoped
    // `document.querySelector('img')` would false-fail on that, not on a
    // sanitization gap.
    // `img` at all, not just `img[onerror]` — the narrower assertion would also
    // pass under the FULL preset, which allows images outright, so it would not
    // actually pin STANDARD's "no media".
    // Anchor: the container must exist, or every null check below is vacuous
    // (they were, while they still queried the long-gone `.prose` class).
    expect(document.querySelector('.rich-text')).not.toBeNull();
    expect(document.querySelector('.rich-text img')).toBeNull();
    // Attribute and URI stripping on tags that ARE allowed.
    expect(document.querySelector('.rich-text [onclick]')).toBeNull();
    expect(document.querySelector('.rich-text a[href^="javascript:"]')).toBeNull();
  });

  it('renders no welcome block when the intro sanitizes away to nothing', async () => {
    // Truthy raw string, empty after sanitizing — gating on the raw value
    // would render an empty padded box.
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
      indexPayload([], '<img src="x"><script>window.__xss = true</script>')
    );

    renderCategoryListPage();

    await waitFor(() => expect(screen.getByText('No boards yet')).toBeInTheDocument());
    expect(document.querySelector('.rich-text')).toBeNull();
  });

  it('renders no welcome block when the CMS intro is empty', async () => {
    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([], ''));

    renderCategoryListPage();

    await waitFor(() => expect(screen.getByText('No boards yet')).toBeInTheDocument());
    expect(document.querySelector('.rich-text')).toBeNull();
  });

  it('calls fetchForumIndex on mount', async () => {
    const fetchSpy = vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));

    renderCategoryListPage();

    await waitFor(() => {
      expect(fetchSpy).toHaveBeenCalledTimes(1);
    });
  });

  it('renders multiple categories in grid layout', async () => {
    const mockCategories = [
      createMockForum({ id: 'cat-1', name: 'Category 1' }),
      createMockForum({ id: 'cat-2', name: 'Category 2' }),
      createMockForum({ id: 'cat-3', name: 'Category 3' }),
    ];

    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(mockCategories));

    renderCategoryListPage();

    // Scope to the card heading — each board's name also appears as a filter
    // chip's fallback label (unmapped slug), so a bare text query is ambiguous.
    await waitFor(() => {
      expect(screen.getByRole('heading', { level: 3, name: 'Category 1' })).toBeInTheDocument();
    });

    expect(screen.getByRole('heading', { level: 3, name: 'Category 2' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { level: 3, name: 'Category 3' })).toBeInTheDocument();
  });

  it('hides loading spinner after data loads', async () => {
    const mockCategories = [createMockForum()];

    vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(mockCategories));

    renderCategoryListPage();

    // Initially should show loading
    expect(screen.getByRole('status')).toBeInTheDocument();

    // After loading, spinner should be gone
    await waitFor(() => {
      expect(screen.queryByRole('status')).not.toBeInTheDocument();
    });
  });

  it('logs errors to console when API fails', async () => {
    const errorMessage = 'Network error';

    vi.spyOn(forumService, 'fetchForumIndex').mockRejectedValue(new Error(errorMessage));

    renderCategoryListPage();

    await waitFor(() => {
      expect(logger.error).toHaveBeenCalled();
    });

    // Check that error was logged with correct format
    expect(logger.error).toHaveBeenCalledWith(
      'Error loading forum categories',
      expect.objectContaining({
        component: 'CategoryListPage',
        error: expect.any(Error),
      })
    );
  });

  describe('board filter chips', () => {
    // Distinct slugs (createMockForum defaults them all to 'plant-care')
    // and one real Canopy slug (pests-diseases) so a passing test proves the
    // identity map is wired into the page, not just into the unit test.
    const boards = [
      createMockForum({ id: 'cat-1', name: 'Pests & Diseases', slug: 'pests-diseases' }),
      createMockForum({ id: 'cat-2', name: 'Care Problems', slug: 'care-problems' }),
      createMockForum({ id: 'cat-3', name: 'Random Board', slug: 'random-board' }),
    ];

    // Board-list membership is checked via the card's h3 heading, not a bare
    // text query: the "Random Board" fixture's slug isn't in the identity
    // map, so its chip label falls back to its own name and the chip row
    // isn't affected by the filter — a bare getByText would match both the
    // card and the (still-visible) chip.
    function cardHeading(name: string) {
      return screen.getByRole('heading', { level: 3, name });
    }
    function queryCardHeading(name: string) {
      return screen.queryByRole('heading', { level: 3, name });
    }

    it('renders one chip per board plus an All chip, using the board identity chip label', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(boards));

      renderCategoryListPage();

      await waitFor(() => expect(cardHeading('Pests & Diseases')).toBeInTheDocument());

      const group = screen.getByRole('group', { name: 'Filter boards' });
      const chips = within(group).getAllByRole('button');
      expect(chips).toHaveLength(boards.length + 1);

      expect(within(group).getByRole('button', { name: 'All' })).toBeInTheDocument();
      // pests-diseases maps to the short "Pests" chip label (spec identity map).
      expect(within(group).getByRole('button', { name: 'Pests' })).toBeInTheDocument();
      expect(within(group).getByRole('button', { name: 'Care' })).toBeInTheDocument();
      // Unknown slug falls back to the board's own name.
      expect(within(group).getByRole('button', { name: 'Random Board' })).toBeInTheDocument();
    });

    it('filters the board list when a chip is clicked, and restores on a second click', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(boards));

      renderCategoryListPage();

      await waitFor(() => expect(cardHeading('Pests & Diseases')).toBeInTheDocument());
      expect(cardHeading('Care Problems')).toBeInTheDocument();
      expect(cardHeading('Random Board')).toBeInTheDocument();

      const group = screen.getByRole('group', { name: 'Filter boards' });
      const pestsChip = within(group).getByRole('button', { name: 'Pests' });

      await userEvent.click(pestsChip);

      expect(pestsChip).toHaveAttribute('aria-pressed', 'true');
      expect(cardHeading('Pests & Diseases')).toBeInTheDocument();
      expect(queryCardHeading('Care Problems')).not.toBeInTheDocument();
      expect(queryCardHeading('Random Board')).not.toBeInTheDocument();

      // Clicking the same chip again clears the filter.
      await userEvent.click(pestsChip);

      expect(pestsChip).toHaveAttribute('aria-pressed', 'false');
      expect(cardHeading('Pests & Diseases')).toBeInTheDocument();
      expect(cardHeading('Care Problems')).toBeInTheDocument();
      expect(cardHeading('Random Board')).toBeInTheDocument();
    });

    it('restores the full list when All is clicked after filtering', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload(boards));

      renderCategoryListPage();

      await waitFor(() => expect(cardHeading('Pests & Diseases')).toBeInTheDocument());

      const group = screen.getByRole('group', { name: 'Filter boards' });
      await userEvent.click(within(group).getByRole('button', { name: 'Care' }));
      expect(queryCardHeading('Pests & Diseases')).not.toBeInTheDocument();

      const allChip = within(group).getByRole('button', { name: 'All' });
      await userEvent.click(allChip);

      expect(allChip).toHaveAttribute('aria-pressed', 'true');
      expect(cardHeading('Pests & Diseases')).toBeInTheDocument();
      expect(cardHeading('Care Problems')).toBeInTheDocument();
      expect(cardHeading('Random Board')).toBeInTheDocument();
    });

    it('does not render the chip row for a single board', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([createMockForum({ id: 'cat-1', name: 'Solo Board' })])
      );

      renderCategoryListPage();

      await waitFor(() => expect(screen.getByText('Solo Board')).toBeInTheDocument());
      expect(screen.queryByRole('group', { name: 'Filter boards' })).not.toBeInTheDocument();
    });
  });

  describe('stale activeBoard filter (round-2 review)', () => {
    // resolveBoardFilter() is the derived-state guard behind CategoryListPage's
    // chip filter. The browser-level scenario it exists for — select a chip,
    // then a refetch's payload no longer contains that board's slug — has no
    // reachable trigger in the current app to exercise end-to-end: the only
    // refetch path is ForumErrorState's Retry, which only renders during an
    // *error* state, and that state replaces the entire board/chip section (so
    // there is never a chip to have selected beforehand). See the exported
    // function's doc comment in CategoryListPage.tsx for the full trace.
    //
    // This is a direct unit test of the pure derivation instead: it fails
    // without the fix (a bare `activeBoard ? categories.filter(...) : categories`
    // would return an empty array here, not the full list) and passes with it.
    const boards = [
      createMockForum({ id: 'cat-1', name: 'Pests & Diseases', slug: 'pests-diseases' }),
      createMockForum({ id: 'cat-2', name: 'Care Problems', slug: 'care-problems' }),
    ];

    it('falls back to "All" when the selected board is no longer in the fetched list', () => {
      const result = resolveBoardFilter(boards, 'a-board-that-no-longer-exists');

      // The effective selection collapses to null — the same value the "All"
      // chip's `active` prop and every per-board chip's `active` prop both
      // read from, so the chip row and the list agree: nothing but "All" is
      // pressed. Missing slug -> effective selection null, pinned directly.
      expect(result.effectiveBoard).toBeNull();
      // The full, unfiltered list — not a blank/empty array over a real
      // selection nobody can act on anymore.
      expect(result.visibleCategories).toEqual(boards);
    });

    it('still filters normally when the selected board is present', () => {
      const result = resolveBoardFilter(boards, 'care-problems');

      expect(result.effectiveBoard).toBe('care-problems');
      expect(result.visibleCategories).toEqual([boards[1]]);
    });

    it('shows all boards when no filter is selected', () => {
      const result = resolveBoardFilter(boards, null);

      expect(result.effectiveBoard).toBeNull();
      expect(result.visibleCategories).toEqual(boards);
    });
  });

  describe('event hero (todo 304 — backend-owned signal)', () => {
    it('renders the event hero, linking to the topic path, using copy from the API', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(forumService.fetchEventHero).mockResolvedValue({
        topic: makeEventHeroTopic(),
      });

      renderCategoryListPage();

      const cta = await screen.findByRole('link', { name: 'Join the conversation' });
      expect(cta).toHaveAttribute('href', '/forum/7-showcase/42-bloom-watch-2026');
      expect(screen.getByText('Community event')).toBeInTheDocument();
      expect(screen.getByText('Bloom Watch 2026')).toBeInTheDocument();
      expect(screen.getByText("Track what's flowering this season.")).toBeInTheDocument();
      expect(screen.queryByText('Ask the canopy')).not.toBeInTheDocument();
    });

    it('keeps the "Ask the canopy" hero when no event is currently featured', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(forumService.fetchEventHero).mockResolvedValue({ topic: null });

      renderCategoryListPage();

      await waitFor(() => expect(screen.getByText('Ask the canopy')).toBeInTheDocument());
      expect(screen.queryByRole('link', { name: 'Join the conversation' })).not.toBeInTheDocument();
    });

    it('keeps the "Ask the canopy" hero when fetchEventHero rejects', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(forumService.fetchEventHero).mockRejectedValue(new Error('network error'));

      renderCategoryListPage();

      await waitFor(() => expect(screen.getByText('Ask the canopy')).toBeInTheDocument());
      expect(screen.queryByRole('link', { name: 'Join the conversation' })).not.toBeInTheDocument();
    });

    it('never surfaces the page error state when fetchEventHero rejects', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([createMockForum({ id: 'cat-1', name: 'Plant Care' })])
      );
      vi.mocked(forumService.fetchEventHero).mockRejectedValue(new Error('network error'));

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { level: 3, name: 'Plant Care' })).toBeInTheDocument()
      );
      expect(screen.queryByText('Error loading categories')).not.toBeInTheDocument();
    });
  });

  describe('the next event as the hero', () => {
    const list = vi.mocked(eventsService.list);
    const { ended: _ended, last_date: _last, next_date: _next, ...market } = createThreadEvent();
    const row = (over: Partial<DateCard['event']> = {}): DateCard => ({
      ...createEventDate('2026-12-26'),
      event: { ...market, ...over },
    });
    const have = (...results: DateCard[]) => list.mockResolvedValue({ results, next: null });

    beforeEach(() => {
      vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
      vi.stubEnv('TZ', 'America/Edmonton');
      vi.mocked(forumService.fetchForumIndex).mockResolvedValue(
        indexPayload([createMockForum({ id: 'cat-1', name: 'Plant Care' })])
      );
    });
    afterEach(() => {
      vi.useRealTimers();
      vi.unstubAllEnvs();
    });
    const hero = (name: string) => screen.findByRole('heading', { level: 2, name });

    it('shows the soonest event with its date and place, in place of the evergreen hero', async () => {
      have(row(), { ...row(), uuid: 'later', event: { ...market, title: 'A later one' } });
      renderCategoryListPage();
      expect(await hero('Riverside Farmers Market')).toBeInTheDocument();
      expect(list).toHaveBeenCalledExactlyOnceWith({ when: 'upcoming' });
      expect(screen.getByText('Community event')).toBeInTheDocument();
      expect(screen.getByText('Sat, Dec 26, 9:00 AM to 3:00 PM')).toBeInTheDocument();
      expect(screen.getByText('Riverside Community Hall, Calgary, AB')).toBeInTheDocument();
      expect(screen.getByRole('link', { name: 'View event' })).toHaveAttribute(
        'href',
        '/events/riverside-market-a1b2c3?date=2026-12-26'
      );
      expect(screen.getByRole('button', { name: 'Browse boards' })).toBeInTheDocument();
      expect(screen.queryByText('Ask the canopy')).not.toBeInTheDocument();
      expect(screen.queryByText('A later one')).not.toBeInTheDocument();
    });

    it('reads an online event as the events pages do', async () => {
      vi.stubEnv('TZ', 'America/Toronto');
      have(row({ is_online: true, venue_name: '', city: '', region: '' }));
      renderCategoryListPage();
      expect(await screen.findByText('Online')).toBeInTheDocument();
      expect(screen.getByText('Sat, Dec 26, 10:00 AM to 4:00 PM your time')).toBeInTheDocument();
    });

    it('is not asked for when a topic is featured, which wins', async () => {
      have(row());
      vi.mocked(forumService.fetchEventHero).mockResolvedValue({ topic: makeEventHeroTopic() });
      renderCategoryListPage();
      expect(await hero('Bloom Watch 2026')).toBeInTheDocument();
      expect(screen.queryByText('Riverside Farmers Market')).not.toBeInTheDocument();
      expect(list).not.toHaveBeenCalled();
    });

    it('never shows the evergreen hero before the event', async () => {
      let answer!: (page: EventPage<DateCard>) => void;
      list.mockReturnValue(new Promise((resolve) => (answer = resolve)));
      renderCategoryListPage();
      await waitFor(() => expect(list).toHaveBeenCalled());
      await act(async () => {});
      expect(screen.queryByText('Ask the canopy')).not.toBeInTheDocument();
      expect(screen.getByRole('status')).toBeInTheDocument();
      await act(async () => answer({ results: [row()], next: null }));
      expect(await hero('Riverside Farmers Market')).toBeInTheDocument();
    });

    it('does not hold the page back for long, nor swap the hero for a late event', async () => {
      let answer!: (page: EventPage<DateCard>) => void;
      list.mockReturnValue(new Promise((resolve) => (answer = resolve)));
      renderCategoryListPage();
      expect(
        await screen.findByRole('heading', { level: 2, name: 'Ask the canopy' }, { timeout: 3000 })
      ).toBeInTheDocument();
      const boards = () => screen.getByRole('heading', { level: 3, name: 'Plant Care' });
      expect(boards()).toBeInTheDocument();
      await act(async () => answer({ results: [row()], next: null }));
      expect(screen.getByRole('heading', { level: 2, name: 'Ask the canopy' })).toBeInTheDocument();
      expect(screen.queryByText('Riverside Farmers Market')).not.toBeInTheDocument();
      expect(boards()).toBeInTheDocument();
    });

    it('keeps the evergreen hero, and the page, when the events do not load', async () => {
      list.mockRejectedValue(new Error('offline'));
      renderCategoryListPage();
      expect(await hero('Ask the canopy')).toBeInTheDocument();
      expect(screen.getByRole('heading', { level: 3, name: 'Plant Care' })).toBeInTheDocument();
      expect(screen.queryByText(/Error loading/i)).not.toBeInTheDocument();
    });

    it('asks again for another member, who may have blocked its host', async () => {
      have(row());
      const page = renderCategoryListPage();
      await hero('Riverside Farmers Market');
      have();
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(makeMyStats());
      page.rerender(
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );
      expect(await hero('Ask the canopy')).toBeInTheDocument();
      expect(list).toHaveBeenCalledTimes(2);
    });
  });

  describe('Your season stat cards', () => {
    it('renders four "Your season" cards with real values when authenticated and stats load', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(makeMyStats());

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { name: 'Your season' })).toBeInTheDocument()
      );
      // Each StatCard's label div is a sibling of its value div under one
      // shared wrapper (StatCard.tsx) — scoping to that wrapper via `within`
      // proves each VALUE belongs to its own label, not just that every
      // number and every label exist somewhere on the page.
      const statCard = (label: string) => screen.getByText(label).parentElement as HTMLElement;
      expect(within(statCard('Identifications')).getByText('7')).toBeInTheDocument();
      expect(
        within(statCard('Identifications')).getByText('13 to Botanist badge')
      ).toBeInTheDocument();
      // The progress bar is a sibling of (not nested inside) the value/label
      // wrapper `statCard()` scopes to (StatCard.tsx) — asserted by its
      // accessible name instead, which is unique on this page. A dedicated
      // name ("Botanist badge progress") rather than reusing the card's own
      // "Identifications" label — a screen reader announcing "progressbar,
      // Identifications, 7 of 20" would misdescribe what's being measured
      // (code review).
      expect(
        screen.getByRole('progressbar', { name: 'Botanist badge progress' })
      ).toBeInTheDocument();
      expect(within(statCard('Posts')).getByText('12')).toBeInTheDocument();
      expect(within(statCard('Solutions')).getByText('3')).toBeInTheDocument();
      expect(within(statCard('Day streak')).getByText('4')).toBeInTheDocument();
      expect(within(statCard('Day streak')).getByText('days in a row')).toBeInTheDocument();
      // The trio is fully replaced, not shown alongside the four cards.
      expect(screen.queryByText('Threads')).not.toBeInTheDocument();
    });

    it('shows badge-complete sublabel and a singular-day streak sublabel at the edges', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(
        makeMyStats({ streak_days: 1, badge_progress: 20, badge_target: 20 })
      );

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { name: 'Your season' })).toBeInTheDocument()
      );
      const statCard = (label: string) => screen.getByText(label).parentElement as HTMLElement;
      expect(
        within(statCard('Identifications')).getByText('Botanist badge complete')
      ).toBeInTheDocument();
      expect(within(statCard('Day streak')).getByText('day in a row')).toBeInTheDocument();
    });

    it('shows a start-streak sublabel at zero, not "0 days in a row"', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(makeMyStats({ streak_days: 0 }));

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { name: 'Your season' })).toBeInTheDocument()
      );
      const statCard = (label: string) => screen.getByText(label).parentElement as HTMLElement;
      expect(
        within(statCard('Day streak')).getByText('Post to start a streak')
      ).toBeInTheDocument();
      expect(within(statCard('Day streak')).queryByText(/days in a row/)).not.toBeInTheDocument();
    });

    it('refetches "Your season" when the signed-in identity changes without a logout (audit M3)', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(makeMyStats({ posts: 120 }));

      const { rerender } = renderCategoryListPage();
      const postsCard = () => screen.getByText('Posts').parentElement as HTMLElement;
      await waitFor(() => expect(within(postsCard()).getByText('120')).toBeInTheDocument());

      // A tab-focus revalidateIdentity() swaps the user object; isAuthenticated
      // (`!!user`) stays true the whole time.
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(makeMyStats({ posts: 345 }));
      vi.mocked(useAuth).mockReturnValue({
        user: { id: 2 },
        isAuthenticated: true,
      } as unknown as ReturnType<typeof useAuth>);
      rerender(
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );

      await waitFor(() => expect(within(postsCard()).getByText('345')).toBeInTheDocument());
      expect(screen.queryByText('120')).not.toBeInTheDocument();
      expect(forumService.fetchMyStats).toHaveBeenCalledTimes(2);
    });

    it('does not fetch "Your season" while auth is still being verified (audit M3)', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([]));
      // AuthProvider seeds `user` from sessionStorage before the backend
      // confirms it — an expired session reads as authenticated for a moment.
      vi.mocked(useAuth).mockReturnValue({
        user: { id: 1 },
        isAuthenticated: true,
        isLoading: true,
      } as unknown as ReturnType<typeof useAuth>);

      renderCategoryListPage();
      // Mount effects have all run once the index fetch has fired.
      await waitFor(() => expect(forumService.fetchForumIndex).toHaveBeenCalledTimes(1));

      expect(forumService.fetchMyStats).not.toHaveBeenCalled();
    });

    it('shows the original trio and no "Your season" heading when anonymous', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([createMockForum({ id: 'cat-1', name: 'Plant Care' })])
      );

      renderCategoryListPage();

      await waitFor(() => expect(screen.getByText('Threads')).toBeInTheDocument());
      expect(screen.getByText('Posts')).toBeInTheDocument();
      expect(screen.queryByRole('heading', { name: 'Your season' })).not.toBeInTheDocument();
      expect(forumService.fetchMyStats).not.toHaveBeenCalled();
    });

    it('hides the stats row (trio absent, no crash) when the authed stats fetch rejects', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([createMockForum({ id: 'cat-1', name: 'Plant Care' })])
      );
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockRejectedValue(new Error('network error'));

      renderCategoryListPage();

      // Page still renders fine: hero and boards are present.
      await waitFor(() => expect(screen.getByText('Ask the canopy')).toBeInTheDocument());
      expect(screen.getByRole('heading', { level: 3, name: 'Plant Care' })).toBeInTheDocument();
      expect(screen.queryByRole('heading', { name: 'Your season' })).not.toBeInTheDocument();
      expect(screen.queryByText('Threads')).not.toBeInTheDocument();
    });
  });

  describe('category headers (todo 665)', () => {
    const ferns = createMockForum({ id: '11', name: 'Ferns', slug: 'ferns' });
    const palms = createMockForum({ id: '12', name: 'Palms', slug: 'palms' });
    const aphids = createMockForum({ id: '21', name: 'Aphids', slug: 'aphids' });
    const sections = () => [
      createMockCategory({ id: '1', name: 'Plants', slug: 'plants', forums: [palms, ferns] }),
      createMockCategory({ id: '2', name: 'Pests', slug: 'pests', forums: [aphids] }),
    ];

    function groupOf(name: string) {
      return screen.getByRole('region', { name });
    }

    it('renders one header per category with its forums beneath, in order', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([ferns, palms, aphids])
      );
      vi.mocked(forumService.fetchCategories).mockResolvedValue(sections());

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { level: 3, name: 'Plants' })).toBeInTheDocument()
      );
      const headers = screen
        .getAllByRole('heading', { level: 3 })
        .map((h) => h.textContent)
        .filter((t) => t === 'Plants' || t === 'Pests');
      expect(headers).toEqual(['Plants', 'Pests']);

      // Forums nest under their own header (h4 beneath the h3), in the
      // category's order — not the flat list's.
      const plants = within(groupOf('Plants'))
        .getAllByRole('heading', { level: 4 })
        .map((h) => h.textContent);
      expect(plants).toEqual(['Palms', 'Ferns']);
      expect(
        within(groupOf('Pests'))
          .getAllByRole('heading', { level: 4 })
          .map((h) => h.textContent)
      ).toEqual(['Aphids']);
    });

    it('narrows each section with the board chips and drops a section left empty', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(
        indexPayload([ferns, palms, aphids])
      );
      vi.mocked(forumService.fetchCategories).mockResolvedValue(sections());

      renderCategoryListPage();
      await waitFor(() => expect(groupOf('Pests')).toBeInTheDocument());

      const chips = screen.getByRole('group', { name: 'Filter boards' });
      await userEvent.click(within(chips).getByRole('button', { name: 'Aphids' }));

      expect(screen.queryByRole('region', { name: 'Plants' })).not.toBeInTheDocument();
      expect(
        within(groupOf('Pests'))
          .getAllByRole('heading', { level: 4 })
          .map((h) => h.textContent)
      ).toEqual(['Aphids']);
    });

    it('falls back to the flat board list when the categories fetch fails', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns, aphids]));
      vi.mocked(forumService.fetchCategories).mockRejectedValue(new Error('404'));

      renderCategoryListPage();

      await waitFor(() =>
        expect(screen.getByRole('heading', { level: 3, name: 'Ferns' })).toBeInTheDocument()
      );
      expect(screen.getByRole('heading', { level: 3, name: 'Aphids' })).toBeInTheDocument();
      expect(screen.queryByRole('region', { name: 'Plants' })).not.toBeInTheDocument();
      expect(logger.error).toHaveBeenCalledWith(
        'Error loading forum categories',
        expect.objectContaining({ component: 'CategoryListPage' })
      );
    });
  });
  describe('collapsible categories (todo 673)', () => {
    const ferns = createMockForum({ id: '11', name: 'Ferns', slug: 'ferns' });
    const aphids = createMockForum({ id: '21', name: 'Aphids', slug: 'aphids' });
    const sections = () => [
      createMockCategory({ id: '1', name: 'Plants', slug: 'plants', forums: [ferns] }),
      createMockCategory({ id: '2', name: 'Pests', slug: 'pests', forums: [aphids] }),
    ];

    beforeEach(() => {
      window.localStorage.clear();
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns, aphids]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue(sections());
    });

    const toggleFor = (name: string) =>
      within(screen.getByRole('heading', { level: 3, name })).getByRole('button', { name });

    it('hides a category’s forums when its header is toggled and flips aria-expanded', async () => {
      renderCategoryListPage();
      await waitFor(() => expect(toggleFor('Plants')).toBeInTheDocument());

      const toggle = toggleFor('Plants');
      expect(toggle).toHaveAttribute('aria-expanded', 'true');
      expect(screen.getByRole('heading', { level: 4, name: 'Ferns' })).toBeVisible();

      await userEvent.click(toggle);

      expect(toggle).toHaveAttribute('aria-expanded', 'false');
      expect(screen.queryByRole('heading', { level: 4, name: 'Ferns' })).not.toBeInTheDocument();
      expect(document.getElementById(toggle.getAttribute('aria-controls')!)).not.toBeVisible();
      // Other categories are untouched.
      expect(toggleFor('Pests')).toHaveAttribute('aria-expanded', 'true');
      expect(screen.getByRole('heading', { level: 4, name: 'Aphids' })).toBeVisible();

      await userEvent.click(toggle);

      expect(toggle).toHaveAttribute('aria-expanded', 'true');
      expect(screen.getByRole('heading', { level: 4, name: 'Ferns' })).toBeVisible();
    });

    it('keeps a guest’s collapsed category collapsed after a reload', async () => {
      const first = renderCategoryListPage();
      await waitFor(() => expect(toggleFor('Plants')).toBeInTheDocument());
      await userEvent.click(toggleFor('Plants'));
      first.unmount();

      renderCategoryListPage();
      await waitFor(() => expect(toggleFor('Plants')).toBeInTheDocument());

      expect(toggleFor('Plants')).toHaveAttribute('aria-expanded', 'false');
      expect(screen.queryByRole('heading', { level: 4, name: 'Ferns' })).not.toBeInTheDocument();
      expect(toggleFor('Pests')).toHaveAttribute('aria-expanded', 'true');
      expect(forumService.saveCollapsedCategories).not.toHaveBeenCalled();
    });

    it('saves a signed-in member’s toggle to their profile, not localStorage', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({
        collapsed_categories: [2],
      } as Awaited<ReturnType<typeof forumService.fetchMyForumProfile>>);
      vi.mocked(forumService.saveCollapsedCategories).mockResolvedValue([2, 1]);

      renderCategoryListPage();
      await waitFor(() => expect(toggleFor('Pests')).toHaveAttribute('aria-expanded', 'false'));

      await userEvent.click(toggleFor('Plants'));

      await waitFor(() =>
        expect(forumService.saveCollapsedCategories).toHaveBeenCalledWith([2, 1])
      );
      expect(window.localStorage.length).toBe(0);
    });
  });

  describe('link rows and read state (todos 670, 671)', () => {
    const ferns = createMockForum({ id: '11', name: 'Ferns', slug: 'ferns', has_unread: true });

    it('renders a category’s link rows as external links', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({
          id: '1',
          name: 'Plants',
          forums: [ferns],
          links: [
            {
              id: '9',
              name: 'Plant shop',
              slug: 'shop',
              link_url: 'https://shop.example.com/',
              track_clicks: true,
              click_count: 3,
            },
          ],
        }),
      ]);

      renderCategoryListPage();
      const link = await screen.findByRole('link', { name: /Plant shop/ });

      expect(link.getAttribute('href')).toMatch(/\/links\/9\/go\/$/);
      expect(within(link).getByText('3 clicks')).toBeInTheDocument();
    });

    it('offers "Mark all read" to a signed-in member and clears the unread markers', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      vi.mocked(forumService.markAllForumsRead).mockResolvedValue(undefined);
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns], has_unread: true }),
      ]);

      renderCategoryListPage();
      await screen.findByText('Unread posts');

      await userEvent.click(screen.getByRole('button', { name: 'Mark all read' }));

      expect(forumService.markAllForumsRead).toHaveBeenCalledTimes(1);
      await waitFor(() => expect(screen.queryByText('Unread posts')).not.toBeInTheDocument());
    });

    it('refetches the boards when the signed-in identity changes in place, dropping the previous account’s unread markers (F63)', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns], has_unread: true }),
      ]);

      const { rerender } = renderCategoryListPage();
      await screen.findByText('Unread posts');

      // Account B has read everything.
      const readFerns = { ...ferns, has_unread: false };
      vi.mocked(forumService.fetchForumIndex).mockResolvedValue(indexPayload([readFerns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [readFerns], has_unread: false }),
      ]);
      vi.mocked(useAuth).mockReturnValue({
        user: { id: 2 },
        isAuthenticated: true,
      } as unknown as ReturnType<typeof useAuth>);
      rerender(
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );

      await waitFor(() => expect(forumService.fetchForumIndex).toHaveBeenCalledTimes(2));
      await waitFor(() => expect(screen.queryByText('Unread posts')).not.toBeInTheDocument());
    });

    it('refetches the boards when the member signs out in place, dropping their unread markers (F63)', async () => {
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns], has_unread: true }),
      ]);

      const { rerender } = renderCategoryListPage();
      await screen.findByText('Unread posts');

      // A tab-focus revalidation finds the session gone: the guest view has
      // no unread markers.
      const guestFerns = { ...ferns, has_unread: false };
      vi.mocked(forumService.fetchForumIndex).mockResolvedValue(indexPayload([guestFerns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [guestFerns], has_unread: false }),
      ]);
      vi.mocked(useAuth).mockReturnValue(mockAuth(false));
      rerender(
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );

      await waitFor(() => expect(forumService.fetchForumIndex).toHaveBeenCalledTimes(2));
      await waitFor(() => expect(screen.queryByText('Unread posts')).not.toBeInTheDocument());
    });

    it('refetches the boards when a guest signs in, showing their unread markers (F63)', async () => {
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      const guestFerns = { ...ferns, has_unread: false };
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([guestFerns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [guestFerns], has_unread: false }),
      ]);

      const { rerender } = renderCategoryListPage();
      await screen.findByRole('heading', { level: 4, name: 'Ferns' });
      expect(screen.queryByText('Unread posts')).not.toBeInTheDocument();

      vi.mocked(forumService.fetchForumIndex).mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns], has_unread: true }),
      ]);
      vi.mocked(useAuth).mockReturnValue(mockAuth(true));
      rerender(
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );

      await waitFor(() => expect(forumService.fetchForumIndex).toHaveBeenCalledTimes(2));
      await screen.findByText('Unread posts');
    });

    it('fetches the boards once on first mount while auth settles (F63)', async () => {
      vi.mocked(forumService.fetchMyStats).mockResolvedValue(null as unknown as ForumMyStats);
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns], has_unread: true }),
      ]);
      const authAt = (user: { id: number } | null, isLoading: boolean) =>
        ({ user, isAuthenticated: !!user, isLoading }) as unknown as ReturnType<typeof useAuth>;
      // A fresh element per render: React skips re-rendering an identical one.
      const page = () => (
        <BrowserRouter>
          <CategoryListPage />
        </BrowserRouter>
      );

      // AuthProvider's sequence: nothing yet, then the stored user, then the
      // backend confirms the same user.
      vi.mocked(useAuth).mockReturnValue(authAt(null, true));
      const { rerender } = render(page());
      vi.mocked(useAuth).mockReturnValue(authAt({ id: 1 }, true));
      rerender(page());
      vi.mocked(useAuth).mockReturnValue(authAt({ id: 1 }, false));
      rerender(page());
      await screen.findByText('Unread posts');

      expect(forumService.fetchForumIndex).toHaveBeenCalledTimes(1);
    });

    it('offers no "Mark all read" to a guest', async () => {
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [ferns] }),
      ]);

      renderCategoryListPage();
      await screen.findByRole('heading', { level: 4, name: /Ferns/ });

      expect(screen.queryByRole('button', { name: 'Mark all read' })).not.toBeInTheDocument();
    });
  });

  describe('display settings and tracked unread counts (todos 669, 672)', () => {
    it('renders the category and forum icon and colour, closed state and image', async () => {
      const ferns = createMockForum({
        id: '11',
        name: 'Ferns',
        slug: 'ferns',
        icon: '🌿',
        colour: 'sage',
        is_closed: true,
      });
      const cacti = createMockForum({
        id: '12',
        name: 'Cacti',
        slug: 'cacti',
        image_url: 'https://cdn.example/cacti.jpg',
      });
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([ferns, cacti]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({
          id: '1',
          name: 'Plants',
          icon: '🪴',
          colour: 'orchid',
          forums: [ferns, cacti],
        }),
      ]);

      renderCategoryListPage();

      const header = await screen.findByRole('heading', { level: 3, name: /Plants/ });
      expect(within(header).getByTestId('category-icon')).toHaveTextContent('🪴');
      expect(header.getAttribute('style')).toContain('var(--gt-sky)');

      const fernsRow = screen.getByRole('link', { name: /Ferns/ });
      const tile = within(fernsRow).getByTestId('forum-tile');
      expect(tile).toHaveTextContent('🌿');
      expect(tile.getAttribute('style')).toContain('var(--gt-leaf)');
      expect(within(fernsRow).getByText('Closed')).toBeInTheDocument();

      const cactiRow = screen.getByRole('link', { name: /Cacti/ });
      expect(within(cactiRow).getByTestId('forum-image')).toHaveAttribute(
        'src',
        'https://cdn.example/cacti.jpg'
      );
    });

    it('shows a tracked forum’s unread count instead of the dot', async () => {
      const tracked = createMockForum({
        id: '11',
        name: 'Ferns',
        slug: 'ferns',
        has_unread: true,
        watch_level: 'tracking',
        unread_count: 4,
      });
      const plain = createMockForum({ id: '12', name: 'Cacti', slug: 'cacti', has_unread: true });
      vi.spyOn(forumService, 'fetchForumIndex').mockResolvedValue(indexPayload([tracked, plain]));
      vi.mocked(forumService.fetchCategories).mockResolvedValue([
        createMockCategory({ id: '1', name: 'Plants', forums: [tracked, plain] }),
      ]);

      renderCategoryListPage();

      const fernsRow = await screen.findByRole('link', { name: /Ferns/ });
      expect(within(fernsRow).getByTestId('forum-unread-count')).toHaveTextContent(
        '4 unread topics'
      );
      expect(within(fernsRow).queryByText('Unread posts')).not.toBeInTheDocument();
      const cactiRow = screen.getByRole('link', { name: /Cacti/ });
      expect(within(cactiRow).queryByTestId('forum-unread-count')).not.toBeInTheDocument();
      expect(within(cactiRow).getByText('Unread posts')).toBeInTheDocument();
    });
  });
});
