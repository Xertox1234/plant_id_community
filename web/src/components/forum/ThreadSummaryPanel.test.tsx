import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, fireEvent, render, screen } from '@testing-library/react';
import ThreadSummaryPanel from './ThreadSummaryPanel';
import * as forumService from '../../services/forumService';
import { logger } from '../../utils/logger';
import type { TopicSummary } from '../../types/forum';

/**
 * ThreadSummaryPanel (todo 414) — the premium "Summarize thread" button.
 *
 * The web has no client-side premium flag, so availability follows the
 * compose-assist contract: the server's 403 latches "this account can't" in the
 * service for the session (a remount on the next thread renders nothing); 429
 * is transient. A 202 `pending` is polled — sparingly, because every poll
 * spends the same 30/h bucket as a click: not below 3 posts, and not while the
 * tab is hidden (todo 433). A 404 is about the thread, not the account.
 */

const READY: TopicSummary = {
  status: 'ready',
  summary: 'The thread settles on bottom-watering once a week.',
  post_count: 5,
  generated_at: '2026-09-24T10:00:00+00:00',
};
const PENDING: TopicSummary = { status: 'pending' };

const summarize = () => screen.getByRole('button', { name: /summarize thread/i });
const statusRegion = () => screen.getByRole('status');

/** Flush the awaited fetch + the next poll timer. */
async function advance(ms: number) {
  await act(async () => {
    await vi.advanceTimersByTimeAsync(ms);
  });
}

/** The todo-346 idiom: an own-property getter shadows jsdom's for the test. */
const setVisibility = (state: DocumentVisibilityState) => {
  Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => state });
};

describe('ThreadSummaryPanel', () => {
  beforeEach(() => {
    // Session-scoped module latch — would otherwise leak from the 403 case.
    forumService.resetTopicSummaryAvailability();
    vi.spyOn(logger, 'error').mockImplementation(() => {});
    vi.useFakeTimers();
    setVisibility('visible');
  });

  afterEach(() => {
    vi.useRealTimers();
    setVisibility('visible');
  });

  it('runs a summary for the topic and renders it as text (premium path)', async () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(READY);
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);
    // Persistent live region: present and EMPTY before anything happens.
    expect(statusRegion()).toBeEmptyDOMElement();
    expect(fetchSummary).not.toHaveBeenCalled();

    fireEvent.click(summarize());
    await advance(0);

    expect(fetchSummary).toHaveBeenCalledWith(12, expect.any(AbortSignal));
    expect(screen.getByText(READY.summary)).toBeInTheDocument();
    expect(screen.getByText(/5 posts/)).toBeInTheDocument();
  });

  it('keeps the button focusable while busy: aria-disabled, never disabled (F131)', async () => {
    let resolve: (s: TopicSummary) => void = () => {};
    const fetchSummary = vi
      .spyOn(forumService, 'fetchTopicSummary')
      .mockImplementation(() => new Promise<TopicSummary>((r) => (resolve = r)));
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    summarize().focus();
    fireEvent.click(summarize());
    await advance(0);

    const busy = screen.getByRole('button', { name: 'Summarizing…' });
    expect(busy).not.toBeDisabled();
    expect(busy).toHaveAttribute('aria-disabled', 'true');
    expect(busy).toHaveFocus();
    fireEvent.click(busy);
    expect(fetchSummary).toHaveBeenCalledTimes(1);

    await act(async () => resolve(READY));
    expect(summarize()).not.toHaveAttribute('aria-disabled');
  });

  it('polls a 202 pending until the summary is ready', async () => {
    const fetchSummary = vi
      .spyOn(forumService, 'fetchTopicSummary')
      .mockResolvedValueOnce(PENDING)
      .mockResolvedValueOnce(READY);
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);
    expect(fetchSummary).toHaveBeenCalledTimes(1);
    // Loading while pending (Button swaps in its loadingText label).
    // aria-disabled, not disabled, so keyboard focus survives (F131).
    expect(screen.getByRole('button', { name: /summarizing/i })).toHaveAttribute(
      'aria-disabled',
      'true'
    );

    await advance(5000);
    expect(fetchSummary).toHaveBeenCalledTimes(2);
    expect(screen.getByText(READY.summary)).toBeInTheDocument();
  });

  it('stops polling after a bounded number of attempts and says to come back', async () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(PENDING);
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(60_000);

    // 1 initial request + 6 polls — never an open-ended loop against a 30/h bucket.
    expect(fetchSummary).toHaveBeenCalledTimes(7);
    expect(statusRegion()).toHaveTextContent(/still being written/i);
    expect(summarize()).toBeEnabled();
  });

  it('shows the throttled message on 429 and keeps the button for later', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(
        429,
        'Rate limit exceeded. Please try again later.',
        'rate_limit_exceeded',
        3600
      )
    );
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent(/summary limit.*about 60 minutes/i);
    expect(summarize()).toBeEnabled();
    expect(forumService.isTopicSummaryUnavailable()).toBe(false);
  });

  it('on 403 (not premium) hides the button, shows the premium notice, and latches', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(403, 'This feature requires a premium account.')
    );
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent('This feature requires a premium account.');
    expect(screen.queryByRole('button', { name: /summarize thread/i })).not.toBeInTheDocument();
    expect(forumService.isTopicSummaryUnavailable()).toBe(true);

    // The next thread (a remount) must not re-offer it: a non-premium user sees nothing.
    unmount();
    const { container } = render(<ThreadSummaryPanel topicId={13} postCount={5} />);
    expect(container).toBeEmptyDOMElement();
  });

  it('says a too-short thread cannot be summarized yet', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue({
      status: 'too_short',
      post_count: 2,
    });
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(screen.getByText(/at least 3 posts/i)).toBeInTheDocument();
  });

  it('shows a generic error for other failures and keeps the button', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(500, 'Internal server error')
    );
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent(/couldn.t summarize this thread/i);
    expect(summarize()).toBeEnabled();
  });

  it('stops polling when unmounted (navigating away mid-generation)', async () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(PENDING);
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);
    expect(fetchSummary).toHaveBeenCalledTimes(1);

    unmount();
    await advance(60_000);
    expect(fetchSummary).toHaveBeenCalledTimes(1);
  });

  it('does not start polling when a request that was in flight at unmount resolves pending', async () => {
    let resolveFirst: (value: TopicSummary) => void = () => {};
    const fetchSummary = vi
      .spyOn(forumService, 'fetchTopicSummary')
      .mockImplementationOnce(
        () =>
          new Promise<TopicSummary>((resolve) => {
            resolveFirst = resolve;
          })
      )
      .mockResolvedValue(PENDING);
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    unmount();
    await act(async () => {
      resolveFirst(PENDING);
    });
    await advance(60_000);

    expect(fetchSummary).toHaveBeenCalledTimes(1);
  });

  // --- PR #816 review round 1 ---

  it('on 401 (expired access cookie) says so, keeps the button, and never latches', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(401, 'Authentication credentials were not provided.')
    );
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent(/session expired/i);
    expect(summarize()).toBeEnabled();
    expect(forumService.isTopicSummaryUnavailable()).toBe(false);
  });

  it('aborts the in-flight request when unmounted', async () => {
    let seen: AbortSignal | undefined;
    vi.spyOn(forumService, 'fetchTopicSummary').mockImplementation((_id, signal) => {
      seen = signal;
      return new Promise<TopicSummary>(() => {});
    });
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);
    expect(seen?.aborted).toBe(false);

    unmount();
    expect(seen?.aborted).toBe(true);
  });

  it('renders the result inside a live region that exists before it arrives', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(READY);
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);
    const region = screen.getByTestId('thread-summary-result');
    expect(region).toHaveAttribute('aria-live', 'polite');
    expect(region).toBeEmptyDOMElement();

    fireEvent.click(summarize());
    await advance(0);

    expect(screen.getByTestId('thread-summary-result')).toBe(region);
    expect(region).toHaveTextContent(READY.summary);
  });

  // --- todo 433 (PR #816 review follow-ups) ---

  it('does not offer the button below 3 posts, says why, and offers it once the thread grows', () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(READY);
    const { rerender } = render(<ThreadSummaryPanel topicId={12} postCount={2} />);

    // No button to click: a click here could only spend a 30/h slot to learn too_short.
    expect(screen.queryByRole('button', { name: /summarize thread/i })).not.toBeInTheDocument();
    expect(screen.getByText(/at least 3 posts/i)).toBeInTheDocument();
    expect(fetchSummary).not.toHaveBeenCalled();

    // A reply lands and the page's live count moves: the button appears.
    rerender(<ThreadSummaryPanel topicId={12} postCount={3} />);
    expect(summarize()).toBeEnabled();
    expect(screen.queryByText(/at least 3 posts/i)).not.toBeInTheDocument();
  });

  it('on 404 (topic gone or restricted) says the thread is unavailable, keeps the button mounted but disabled, and does not latch', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(404, 'No Topic matches the given query.')
    );
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent(/thread is unavailable/i);
    // No retry: each one would spend a 30/h slot on a thread that cannot answer.
    // Disabled, not unmounted (owner decision 2026-10-11, todo 554): unmounting
    // the button just clicked dropped keyboard focus to <body>.
    expect(summarize()).toBeDisabled();
    // Nothing about the ACCOUNT changed: no service latch, and the next thread offers it.
    expect(forumService.isTopicSummaryUnavailable()).toBe(false);
    unmount();
    render(<ThreadSummaryPanel topicId={13} postCount={5} />);
    expect(summarize()).toBeEnabled();
  });

  // Anchored on the period (todo 554): a substring match let the pre-fix
  // "about 1 minutes" pass as "about 1 minute", and 45 s is a case the old
  // minutes-only formula got wrong outright.
  it.each([
    [45, /about 45 seconds\./],
    [60, /about 1 minute\./],
    [90, /about 2 minutes\./],
  ])('pluralizes the throttled wait (%i s)', async (retryAfter, text) => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockRejectedValue(
      new forumService.TopicSummaryError(
        429,
        'Rate limit exceeded. Please try again later.',
        'rate_limit_exceeded',
        retryAfter
      )
    );
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);

    expect(statusRegion()).toHaveTextContent(text);
  });

  it('waits for the tab to be visible before the next poll, spending none of the poll budget while hidden', async () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(PENDING);
    render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);
    expect(fetchSummary).toHaveBeenCalledTimes(1);

    setVisibility('hidden');
    // Far past MAX_POLLS worth of delays: no poll, and no "still being
    // written" either — hidden time is a wait, not a poll.
    await advance(60_000);
    expect(fetchSummary).toHaveBeenCalledTimes(1);
    expect(statusRegion()).toBeEmptyDOMElement();

    setVisibility('visible');
    await act(async () => {
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await advance(0);
    expect(fetchSummary).toHaveBeenCalledTimes(2);
  });

  it('abandons a hidden-tab wait on unmount instead of polling when the tab returns', async () => {
    const fetchSummary = vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(PENDING);
    const { unmount } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);

    fireEvent.click(summarize());
    await advance(0);
    setVisibility('hidden');
    await advance(5000); // the poll delay elapsed; the run is parked on visibility
    // The unmount itself must remove the listener (todo 554): without the
    // cleanup the leaked listener settled on the dispatch below and the run
    // still exited at its token check, so the poll count alone could not tell.
    const removeListener = vi.spyOn(document, 'removeEventListener');
    unmount();
    expect(removeListener).toHaveBeenCalledWith('visibilitychange', expect.any(Function));
    removeListener.mockRestore();

    setVisibility('visible');
    await act(async () => {
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await advance(60_000);
    expect(fetchSummary).toHaveBeenCalledTimes(1);
  });
  it('never shows the too-short line beside a summary already shown (todo 554)', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue(READY);
    const { rerender } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);
    fireEvent.click(summarize());
    await advance(0);
    expect(screen.getByText(READY.summary)).toBeInTheDocument();

    // A post deleted after the summary was written drops the count below MIN_POSTS.
    rerender(<ThreadSummaryPanel topicId={12} postCount={2} />);

    expect(screen.getByText(READY.summary)).toBeInTheDocument();
    expect(screen.queryByText(/at least 3 posts/i)).not.toBeInTheDocument();
  });

  it('keeps explaining a server too_short once the count drops below MIN_POSTS (todo 588)', async () => {
    vi.spyOn(forumService, 'fetchTopicSummary').mockResolvedValue({
      status: 'too_short',
      post_count: 2,
    });
    const { rerender } = render(<ThreadSummaryPanel topicId={12} postCount={5} />);
    fireEvent.click(summarize());
    await advance(0);
    expect(screen.getAllByText(/at least 3 posts/i)).toHaveLength(1);

    // The page's count catches up with the server's: the button goes, and the
    // line that explains why must stay, once (not zero times, not twice).
    rerender(<ThreadSummaryPanel topicId={12} postCount={2} />);

    expect(screen.queryByRole('button', { name: /summarize thread/i })).not.toBeInTheDocument();
    expect(screen.getAllByText(/at least 3 posts/i)).toHaveLength(1);
  });
});
