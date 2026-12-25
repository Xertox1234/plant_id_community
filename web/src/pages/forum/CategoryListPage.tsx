import { useState, useEffect, useMemo, useRef } from 'react';
import { Link } from 'react-router-dom';
import { ChevronDown, Layers, MessagesSquare, Reply } from 'lucide-react';
import {
  fetchCategories,
  fetchForumIndex,
  fetchRecentTopics,
  fetchMyStats,
  fetchEventHero,
  markAllForumsRead,
} from '../../services/forumService';
import { createSafeMarkup, SANITIZE_PRESETS } from '../../utils/sanitize';
import ForumCard, { ForumLinkCard } from '../../components/forum/ForumCard';
import { forumAccent } from '../../utils/forumDisplay';
import SeasonStatsGrid from '../../components/forum/SeasonStatsGrid';
import NextEventHero from '../../components/forum/NextEventHero';
import ForumErrorState from '../../components/forum/ForumErrorState';
import { CategoryListSkeleton } from '../../components/forum/ForumSkeleton';
import HeroCard from '../../components/ui/HeroCard';
import StatCard from '../../components/ui/StatCard';
import Card from '../../components/ui/Card';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import Chip from '../../components/ui/Chip';
import RailSlot from '../../components/layout/RailSlot';
import CommunityExpertsModule from '../../components/forum/rail/CommunityExpertsModule';
import ActiveNowModule from '../../components/forum/rail/ActiveNowModule';
import FromTheBlogModule from '../../components/forum/rail/FromTheBlogModule';
import PageMeta from '../../components/PageMeta';
import { useScrollToTop } from '../../hooks/useScrollToTop';
import { useNextEvent } from '../../hooks/useNextEvent';
import { useCollapsedCategories } from '../../hooks/useCollapsedCategories';
import { useAuth } from '../../contexts/AuthContext';
import { logger } from '../../utils/logger';
import { eventHeroTopicPath } from '../../utils/forumUrls';
import { boardIdentity } from '../../utils/forumTones';
import { resolveBoardFilter } from '../../utils/forumBoardFilter';
import type { Category, Forum, ForumMyStats, RecentTopic, EventHeroTopic } from '@/types';
import { FEATURED_ART_WIDTH } from '../../components/ui/dimensions';

// The landing rail's recent-activity fetch, passed through to
// ActiveNowModule (which re-slices its own display to 3 regardless of how
// many rows this carries). Previously inflated to 20 to keep a client-side
// event-hero inference from evicting a still-pinned topic out of the window
// — that inference is retired (todo 304, backend-owned event signal now),
// so this is back to a small display-only fetch.
const RECENT_TOPICS_FETCH_LIMIT = 5;

/**
 * CategoryListPage Component
 *
 * Forum homepage - displays all top-level categories.
 * Route: /forum
 */
export default function CategoryListPage() {
  useScrollToTop();
  const { user, isAuthenticated, isLoading: authLoading } = useAuth();
  // Every visible forum, flat (`GET boards/`): the stats row and the chips.
  const [categories, setCategories] = useState<Forum[]>([]);
  // The same forums grouped under their categories (`GET categories/`, todo
  // 665). null = not available (fetch failed, or an older backend without the
  // endpoint): the board list then renders flat, as it did before categories.
  const [sections, setSections] = useState<Category[] | null>(null);
  // CMS-authored welcome copy (ForumIndex.intro, audit L2). Sanitized
  // server-side too — this is the second layer, not the only one.
  const [intro, setIntro] = useState<string>('');
  // The landing rail's recent-activity feed (ActiveNowModule).
  const [recentTopics, setRecentTopics] = useState<RecentTopic[]>([]);
  // The CMS-featured "Community event" hero (todo 304) — backend-owned, no
  // recency-window coupling. undefined is "not known yet"; null covers "fetch
  // failed" and "nothing featured", and then the next event is the hero.
  const [eventHero, setEventHero] = useState<EventHeroTopic | null | undefined>(undefined);
  const [loading, setLoading] = useState<boolean>(true);
  const { next: nextEvent, loading: nextEventLoading } = useNextEvent(eventHero === null, !loading);
  const [error, setError] = useState<string | null>(null);
  // Bumping this re-runs the load effect — drives both the initial fetch and
  // the error-state Retry, each run getting its own `ignore` cleanup flag.
  const [reloadKey, setReloadKey] = useState(0);
  // Client-side board filter for the chip row — null means "All".
  const [activeBoard, setActiveBoard] = useState<string | null>(null);
  // "Your season" — null covers both "not fetched yet" and "fetch failed",
  // both of which hide the row rather than erroring the page.
  const [myStats, setMyStats] = useState<ForumMyStats | null>(null);
  const boardsRef = useRef<HTMLDivElement>(null);
  // Collapsed category headers (todo 673): on the member's profile, or in
  // localStorage for a guest.
  const { isCollapsed, toggle: toggleCategory } = useCollapsedCategories({
    isAuthenticated,
    authLoading,
    userId: user?.id,
  });
  // "Mark all read" (todo 671) in flight / failed.
  const [markingAll, setMarkingAll] = useState(false);
  const [markAllError, setMarkAllError] = useState<string | null>(null);

  useEffect(() => {
    // react.dev's prescribed race guard: a stale response (unmount, or a retry
    // superseding an in-flight request) is dropped instead of setting state.
    let ignore = false;
    const loadCategories = async () => {
      try {
        setLoading(true);
        setError(null);
        setEventHero(undefined);

        const [{ forums: boards, intro: welcome }, grouped, recent] = await Promise.all([
          fetchForumIndex(),
          // The category headers. A failure degrades to the flat list rather
          // than failing the page: every forum is still in `boards`. Wrapped
          // in a `.then` so even a synchronous throw lands in the `.catch`.
          Promise.resolve()
            .then(() => fetchCategories())
            .catch((err) => {
              logger.error('Error loading forum categories', {
                component: 'CategoryListPage',
                error: err,
              });
              return null;
            }),
          // ActiveNowModule's feed — a nice-to-have on top of the board
          // list, not a dependency of it, so a failure here must never
          // surface the page's error state.
          fetchRecentTopics(RECENT_TOPICS_FETCH_LIMIT).catch((err) => {
            logger.error('Error loading recent topics', {
              component: 'CategoryListPage',
              error: err,
            });
            return [];
          }),
          // The event hero (todo 304) — same "nice-to-have, never fails the
          // page" treatment. Set as soon as it is known, so that the next
          // event is asked for beside the rest and not after it.
          fetchEventHero()
            .catch((err) => {
              logger.error('Error loading event hero', {
                component: 'CategoryListPage',
                error: err,
              });
              return { topic: null };
            })
            .then(({ topic }) => {
              if (!ignore) setEventHero(topic);
            }),
        ]);
        if (ignore) return;
        setCategories(boards);
        setSections(Array.isArray(grouped) && grouped.length > 0 ? grouped : null);
        setIntro(welcome);
        setRecentTopics(recent);
      } catch (err) {
        if (ignore) return;
        logger.error('Error loading forum categories', {
          component: 'CategoryListPage',
          error: err,
        });
        setError(err instanceof Error ? err.message : 'Failed to load categories');
      } finally {
        if (!ignore) setLoading(false);
      }
    };

    loadCategories();
    return () => {
      ignore = true;
    };
  }, [reloadKey]);

  // The boards carry per-viewer data (unread markers), so any change of viewer
  // re-runs the load above, like the error-state Retry (F63): an account swap,
  // a sign-out seen on tab focus (id -> null) and a guest signing in
  // (null -> id). Compared only once auth has settled, and the first settled
  // viewer is the baseline, so AuthProvider's mount sequence (null, then the
  // stored user, then the confirmed one) never fetches the boards twice.
  const viewerId = user?.id ?? null;
  const settledViewerRef = useRef<number | null | undefined>(undefined);
  useEffect(() => {
    if (authLoading) return;
    const previous = settledViewerRef.current;
    settledViewerRef.current = viewerId;
    if (previous !== undefined && previous !== viewerId) {
      setReloadKey((k) => k + 1);
    }
  }, [authLoading, viewerId]);

  // "Your season" stats — a separate effect (and its own ignore guard) so an
  // unauthenticated visitor never triggers the auth-only request, and so a
  // failure here can never fail the board list above.
  // Keyed on the IDENTITY, not just `isAuthenticated` (audit 2026-09-04 M3;
  // docs/rules/react.md): `isAuthenticated` is `!!user`, so a tab-focus
  // `revalidateIdentity()` that swaps account A for account B never flips it,
  // and A's private numbers would stay on screen under B's session. And gated
  // on `!authLoading`: AuthProvider seeds `user` from sessionStorage before the
  // backend verifies it, so an expired session reads as authenticated for the
  // first render — long enough to fire a request that 401s (todo 315).
  const userId = user?.id;
  useEffect(() => {
    let ignore = false;
    if (authLoading) return;
    if (!isAuthenticated) {
      setMyStats(null);
      return;
    }
    // Identity changed (or first load): never show the previous account's
    // stats while the new ones are in flight.
    setMyStats(null);
    fetchMyStats()
      .then((stats) => {
        if (!ignore) setMyStats(stats);
      })
      .catch((err) => {
        if (ignore) return;
        logger.error('Error loading forum stats', {
          component: 'CategoryListPage',
          error: err,
        });
        setMyStats(null);
      });
    return () => {
      ignore = true;
    };
  }, [isAuthenticated, authLoading, userId]);

  const markAllRead = async () => {
    setMarkingAll(true);
    setMarkAllError(null);
    try {
      await markAllForumsRead();
      // Every forum is read now: clear the markers without a refetch.
      setSections((prev) =>
        prev
          ? prev.map((section) => ({
              ...section,
              has_unread: false,
              forums: section.forums.map((f) => ({
                ...f,
                has_unread: false,
                // A tracked forum's count clears with it (todo 672).
                ...(f.unread_count != null ? { unread_count: 0 } : {}),
              })),
            }))
          : prev
      );
    } catch (err) {
      logger.error('Error marking all forums read', {
        component: 'CategoryListPage',
        error: err,
      });
      setMarkAllError('Could not mark the forums read. Try again.');
    } finally {
      setMarkingAll(false);
    }
  };

  // Sanitize once so the render can gate on the result rather than the input.
  const introMarkup = useMemo(() => createSafeMarkup(intro, SANITIZE_PRESETS.STANDARD), [intro]);

  // The hero is part of the first paint: shown later, it would replace another
  // one under the reader's eyes.
  if (loading || (!error && nextEventLoading)) {
    return (
      <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
        <CategoryListSkeleton />
      </div>
    );
  }

  if (error) {
    return (
      <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
        <ForumErrorState
          title="Error loading categories"
          message={error}
          onRetry={() => setReloadKey((k) => k + 1)}
        />
      </div>
    );
  }

  const totalThreads = categories.reduce((sum, c) => sum + (c.thread_count || 0), 0);
  const totalPosts = categories.reduce((sum, c) => sum + (c.post_count || 0), 0);
  const { effectiveBoard, visibleCategories } = resolveBoardFilter(categories, activeBoard);

  // Same hero art either way — hoisted so both HeroCard branches share it.
  const heroArt = (
    <img
      src="/illustrations/hero-forum.webp"
      alt=""
      width={280}
      height={280}
      className={`canopy-float ${FEATURED_ART_WIDTH}`}
    />
  );

  const scrollToBoards = () => {
    const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    boardsRef.current?.scrollIntoView({
      behavior: reduceMotion ? 'auto' : 'smooth',
      block: 'start',
    });
  };

  return (
    <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
      <PageMeta
        title="Community Forum · Houseplant MD"
        description="Connect with fellow plant enthusiasts, share knowledge, and get help with your plants in the Houseplant MD community."
      />

      {/* HeroCard's title renders as an h2 by design — the page still needs
          exactly one h1 for the document outline. */}
      <h1 className="sr-only">Community forum</h1>

      {eventHero ? (
        <HeroCard
          eyebrow={eventHero.eyebrow}
          title={eventHero.title}
          description={eventHero.description}
          actions={
            <>
              <ButtonLink to={eventHeroTopicPath(eventHero)} variant="primary">
                Join the conversation
              </ButtonLink>
              <Button variant="ghost" onClick={scrollToBoards}>
                Browse boards
              </Button>
            </>
          }
          art={heroArt}
        />
      ) : nextEvent ? (
        <NextEventHero row={nextEvent} onBrowse={scrollToBoards} />
      ) : (
        <HeroCard
          eyebrow="Houseplant MD · Community"
          title="Ask the canopy"
          description="Get help with an ailing plant, show off a thriving one, and swap care notes with people who love the same leaves you do."
          actions={
            <>
              <ButtonLink to="/forum/new-thread" variant="primary">
                Start a thread
              </ButtonLink>
              <ButtonLink to="/forum/search" variant="ghost">
                Search the forum
              </ButtonLink>
            </>
          }
          art={heroArt}
        />
      )}

      {/* CMS welcome copy (audit L2) — an editor's own onboarding words.
          Sanitized here as well as on the server; gated on the SANITIZED html,
          not the raw string. */}
      {introMarkup.__html && (
        <div className="rich-text mt-6" dangerouslySetInnerHTML={introMarkup} />
      )}

      {isAuthenticated
        ? myStats && (
            <>
              <h2 className="gt-h3 mt-8">Your season</h2>
              <SeasonStatsGrid stats={myStats} className="mt-6" />
            </>
          )
        : categories.length > 0 && (
            <div className="mt-6 grid grid-cols-1 gap-4 sm:grid-cols-3">
              <StatCard
                icon={<Layers className="h-4 w-4" aria-hidden="true" />}
                value={categories.length}
                label="Boards"
                tone="sage"
              />
              <StatCard
                icon={<MessagesSquare className="h-4 w-4" aria-hidden="true" />}
                value={totalThreads}
                label="Threads"
                tone="pollen"
              />
              <StatCard
                icon={<Reply className="h-4 w-4" aria-hidden="true" />}
                value={totalPosts}
                label="Posts"
                tone="orchid"
              />
            </div>
          )}

      <div ref={boardsRef}>
        <div className="mt-8 flex flex-wrap items-center justify-between gap-3">
          <h2 className="gt-h3">Boards</h2>
          {isAuthenticated && sections && (
            <Button variant="ghost" onClick={markAllRead} disabled={markingAll}>
              {markingAll ? 'Marking…' : 'Mark all read'}
            </Button>
          )}
        </div>
        {markAllError && (
          <p role="alert" className="mt-2 text-sm text-error">
            {markAllError}
          </p>
        )}

        {categories.length > 1 && (
          <div
            className="mt-6 flex flex-wrap items-center gap-2"
            role="group"
            aria-label="Filter boards"
          >
            <Chip
              // effectiveBoard rather than a bare `activeBoard === null`
              // check: a stale selection (its board no longer in the fetched
              // list) collapses to null here too, so "All" and the filtered
              // list below always agree about what's selected — identical to
              // the old check whenever activeBoard is genuinely null or
              // genuinely present.
              active={effectiveBoard === null}
              onClick={() => setActiveBoard(null)}
              className="min-h-11"
            >
              All
            </Chip>
            {categories.map((c) => (
              <Chip
                key={c.id}
                active={effectiveBoard === c.slug}
                onClick={() => setActiveBoard((prev) => (prev === c.slug ? null : c.slug))}
                className="min-h-11"
              >
                {boardIdentity(c.slug, c.name).chipLabel}
              </Chip>
            ))}
          </div>
        )}

        {categories.length === 0 ? (
          /* Empty state (audit L2): says what the forum is for and offers a way
             out, rather than "check back soon" — which reads as broken. */
          <Card className="mt-6 px-6 py-12 text-center">
            <p className="gt-h3 text-ink">No boards yet</p>
            <p className="mx-auto mt-2 max-w-prose text-sm text-ink-2">
              This community is just getting started. Boards are where plant questions, care tips
              and ID help get discussed — they&rsquo;ll show up here as soon as a moderator adds
              one.
            </p>
            <Link
              to="/identify"
              className="mt-4 inline-block text-sm font-medium text-primary transition-colors hover:text-primary/80"
            >
              Identify a plant in the meantime →
            </Link>
          </Card>
        ) : sections ? (
          /* One header per category with its forums beneath (todo 665). The
             chip filter narrows each section; a section left empty by it is
             skipped, as the backend skips a category with nothing visible. */
          <div className="mt-6 flex flex-col gap-8">
            {sections.map((section) => {
              const forums = section.forums.filter(
                (f) => effectiveBoard === null || f.slug === effectiveBoard
              );
              // Links are not boards, so a board filter hides them.
              const links = effectiveBoard === null ? (section.links ?? []) : [];
              if (forums.length === 0 && links.length === 0) return null;
              const headingId = `forum-category-${section.id}`;
              const listId = `forum-category-${section.id}-rows`;
              const collapsed = isCollapsed(section.id);
              return (
                <section key={section.id} aria-labelledby={headingId}>
                  <h3
                    id={headingId}
                    className="gt-label text-ink-2"
                    style={
                      forumAccent(section.colour)
                        ? { color: forumAccent(section.colour) }
                        : undefined
                    }
                    data-colour={section.colour || undefined}
                  >
                    {/* Collapsible header (todo 673): the whole name is the
                        toggle, so the target is the row, not a tiny chevron. */}
                    <button
                      type="button"
                      aria-expanded={!collapsed}
                      aria-controls={listId}
                      onClick={() => toggleCategory(section.id)}
                      className="inline-flex min-h-11 items-center gap-1.5 rounded-sm text-left transition-colors hover:text-ink"
                    >
                      <ChevronDown
                        aria-hidden="true"
                        className={`h-4 w-4 transition-transform motion-reduce:transition-none ${collapsed ? '-rotate-90' : ''}`}
                      />
                      {section.icon && (
                        <span aria-hidden="true" data-testid="category-icon">
                          {section.icon}
                        </span>
                      )}
                      {section.name}
                      {section.has_unread && <span className="sr-only"> (unread posts)</span>}
                    </button>
                  </h3>
                  {!collapsed && section.description && (
                    <p className="mt-1 max-w-prose text-sm text-ink-2">{section.description}</p>
                  )}
                  {/* `hidden`, not unmounted, so aria-controls always names
                      an element. */}
                  <div id={listId} hidden={collapsed} className="mt-3 flex flex-col gap-3">
                    {forums.map((forum) => (
                      <ForumCard key={forum.id} forum={forum} headingLevel="h4" />
                    ))}
                    {links.map((link) => (
                      <ForumLinkCard key={`link-${link.id}`} link={link} headingLevel="h4" />
                    ))}
                  </div>
                </section>
              );
            })}
          </div>
        ) : (
          <div className="mt-6 flex flex-col gap-3">
            {visibleCategories.map((forum) => (
              <ForumCard key={forum.id} forum={forum} />
            ))}
          </div>
        )}
      </div>

      <RailSlot>
        <CommunityExpertsModule />
        <ActiveNowModule topics={recentTopics} />
        <FromTheBlogModule />
      </RailSlot>
    </div>
  );
}
