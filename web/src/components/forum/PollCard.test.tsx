import { describe, it, expect, vi } from 'vitest';
import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import PollCard from './PollCard';
import { ForumApiError } from '../../services/forumService';
import type { ThreadPoll } from '@/types';

function makePoll(overrides: Partial<ThreadPoll> = {}): ThreadPoll {
  return {
    id: 1,
    question: 'Best soil for aroids?',
    closes_at: null,
    is_closed: false,
    max_choices: 1,
    options: [
      { id: 10, text: 'Peat', order: 0, vote_count: 0 },
      { id: 11, text: 'Coir', order: 1, vote_count: 0 },
    ],
    total_votes: 0,
    my_vote_option_ids: [],
    ...overrides,
  };
}

/** A three-option, pick-up-to-two poll (todo 349). */
function makeMultiPoll(overrides: Partial<ThreadPoll> = {}): ThreadPoll {
  return makePoll({
    id: 2,
    question: 'Which pests have you seen this year?',
    max_choices: 2,
    options: [
      { id: 20, text: 'Aphids', order: 0, vote_count: 0 },
      { id: 21, text: 'Mites', order: 1, vote_count: 0 },
      { id: 22, text: 'Scale', order: 2, vote_count: 0 },
    ],
    ...overrides,
  });
}

describe('PollCard', () => {
  it('renders the question and offers each option as a vote control', () => {
    render(<PollCard poll={makePoll()} onVote={vi.fn()} canVote />);

    expect(screen.getByRole('heading', { name: /Best soil for aroids/i })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Peat' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Coir' })).toBeInTheDocument();
  });

  it('hides results until the viewer has voted, so the tally cannot anchor them', () => {
    render(
      <PollCard
        poll={makePoll({
          total_votes: 50,
          options: [
            { id: 10, text: 'Peat', order: 0, vote_count: 49 },
            { id: 11, text: 'Coir', order: 1, vote_count: 1 },
          ],
        })}
        onVote={vi.fn()}
        canVote
      />
    );

    // The lopsided per-option counts are not on screen…
    expect(screen.queryByText(/49/)).not.toBeInTheDocument();
    expect(screen.queryByText(/98%/)).not.toBeInTheDocument();
    // …but "how many have answered" is, which is not itself a nudge.
    expect(screen.getByText(/50 votes/i)).toBeInTheDocument();
  });

  it('voting replaces local state with the SERVER-recomputed poll', async () => {
    // The count the client shows must come from the response, never from a
    // local increment — this poll comes back with 7, not 0+1.
    const onVote = vi.fn().mockResolvedValue(
      makePoll({
        total_votes: 7,
        my_vote_option_ids: [10],
        options: [
          { id: 10, text: 'Peat', order: 0, vote_count: 5 },
          { id: 11, text: 'Coir', order: 1, vote_count: 2 },
        ],
      })
    );
    render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));

    expect(onVote).toHaveBeenCalledWith([10]);
    expect(await screen.findByText(/7 votes/i)).toBeInTheDocument();
    expect(screen.getByText('5 (71%)')).toBeInTheDocument();
    expect(screen.getByText('2 (29%)')).toBeInTheDocument();
    // Exact, not /your vote/i — that substring also matches the "your vote is
    // final" footer, so the loose regex finds two elements.
    expect(screen.getByText('your vote')).toBeInTheDocument();
  });

  it('shows results and no vote controls once the viewer has voted', () => {
    render(
      <PollCard
        poll={makePoll({
          my_vote_option_ids: [11],
          total_votes: 3,
          options: [
            { id: 10, text: 'Peat', order: 0, vote_count: 1 },
            { id: 11, text: 'Coir', order: 1, vote_count: 2 },
          ],
        })}
        onVote={vi.fn()}
        canVote
      />
    );

    expect(screen.queryByRole('button', { name: 'Peat' })).not.toBeInTheDocument();
    expect(screen.getByText('2 (67%)')).toBeInTheDocument();
    // A second vote is refused server-side, so the UI says so rather than
    // implying the choice can be changed.
    expect(screen.getByText(/your vote is final/i)).toBeInTheDocument();
  });

  it('surfaces a failed vote and leaves the controls usable', async () => {
    const onVote = vi.fn().mockRejectedValue(new Error('You have already voted in this poll.'));
    render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));

    expect(await screen.findByRole('alert')).toHaveTextContent(/already voted/i);
    // No optimistic count was applied, so nothing needs walking back.
    expect(screen.getByText(/0 votes/i)).toBeInTheDocument();
    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Peat' })).not.toBeDisabled();
    });
  });

  it('a 409 (already voted elsewhere) permanently disables voting without switching to results, unlike a transient failure', async () => {
    // Simulates a stale local my_vote_option_ids: another tab already
    // recorded this viewer's vote, so the server rejects it as a duplicate
    // even though `current` here still shows null (0 votes). Branching on
    // status, not message text, per this codebase's established discipline
    // (EditHistoryDialog's identical 403 check).
    const onVote = vi.fn().mockRejectedValue(new ForumApiError('Conflict', 409));
    render(<PollCard poll={makePoll({ total_votes: 0 })} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));

    expect(await screen.findByRole('alert')).toHaveTextContent(/already voted/i);
    // Unlike the transient-failure case below, the controls must NOT stay
    // clickable — a retry here can only ever 409 again. But they also must
    // NOT switch to the results view: `current` was never refetched, so a
    // results panel here would show a fabricated "0 votes" instead of the
    // real tally.
    expect(screen.getByRole('button', { name: 'Peat' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Coir' })).toBeDisabled();
    expect(screen.queryByText(/0 \(0%\)/)).not.toBeInTheDocument();
  });

  it('a 409 on a poll whose close time has passed says it closed, not that you voted (F145)', async () => {
    // The page loaded while the poll was open; it closed before the click.
    // The server answers 409 for both cases, and a poll closes only by its
    // closes_at, so the passed close time is what tells them apart.
    const onVote = vi.fn().mockRejectedValue(new ForumApiError('This poll has closed.', 409));
    render(
      <PollCard
        poll={makePoll({ closes_at: new Date(Date.now() - 60_000).toISOString() })}
        onVote={onVote}
        canVote
      />
    );

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));

    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent(/poll has closed/i);
    expect(alert).not.toHaveTextContent(/already voted/i);
    expect(screen.getByRole('button', { name: 'Peat' })).toBeDisabled();
  });

  it('mounts the error region empty rather than creating it on failure', () => {
    // A conditionally-rendered role node is generally not announced when it
    // appears; asserting it exists and is empty up front is what proves the
    // region is persistent (findByText after the fact passes either way).
    render(<PollCard poll={makePoll()} onVote={vi.fn()} canVote />);

    expect(screen.getByRole('alert')).toHaveTextContent('');
  });

  it('shows results but no vote controls to a signed-out viewer', () => {
    render(<PollCard poll={makePoll({ total_votes: 4 })} onVote={vi.fn()} canVote={false} />);

    expect(screen.queryByRole('button', { name: 'Peat' })).toBeDisabled();
    expect(screen.getByText(/sign in to vote/i)).toBeInTheDocument();
  });

  it('shows a closed poll with results and no vote controls', () => {
    render(
      <PollCard
        poll={makePoll({
          is_closed: true,
          closes_at: '2026-01-01T00:00:00Z',
          total_votes: 2,
          options: [
            { id: 10, text: 'Peat', order: 0, vote_count: 2 },
            { id: 11, text: 'Coir', order: 1, vote_count: 0 },
          ],
        })}
        onVote={vi.fn()}
        canVote
      />
    );

    expect(screen.getByText('Closed')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Peat' })).not.toBeInTheDocument();
    expect(screen.getByText('2 (100%)')).toBeInTheDocument();
  });

  it('renders 0% rather than dividing by zero when nobody has voted', () => {
    render(<PollCard poll={makePoll({ is_closed: true })} onVote={vi.fn()} canVote />);

    expect(screen.getAllByText('0 (0%)')).toHaveLength(2);
  });

  it('ignores a second click while a vote is in flight', async () => {
    let resolveVote: (poll: ThreadPoll) => void = () => {};
    const onVote = vi
      .fn()
      .mockImplementation(() => new Promise<ThreadPoll>((res) => (resolveVote = res)));
    render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));
    await userEvent.click(screen.getByRole('button', { name: 'Coir' }));

    expect(onVote).toHaveBeenCalledTimes(1);
    resolveVote(makePoll({ my_vote_option_ids: [10], total_votes: 1 }));
  });

  it('resyncs to an updated poll prop on a same-thread refresh (todo 320 #2)', () => {
    // Simulates ThreadDetailPage refetching `thread` (e.g. after a block/
    // unblock bumps reloadKey) with the SAME poll id but someone else's
    // vote now counted — `key={poll.id}` does not remount for this case,
    // so only the resync effect can pick it up.
    const initialPoll = makePoll({
      my_vote_option_ids: [10],
      total_votes: 3,
      options: [
        { id: 10, text: 'Peat', order: 0, vote_count: 2 },
        { id: 11, text: 'Coir', order: 1, vote_count: 1 },
      ],
    });
    const { rerender } = render(<PollCard poll={initialPoll} onVote={vi.fn()} canVote />);
    expect(screen.getByText('2 (67%)')).toBeInTheDocument();

    const refetchedPoll = makePoll({
      my_vote_option_ids: [10],
      total_votes: 4,
      options: [
        { id: 10, text: 'Peat', order: 0, vote_count: 3 },
        { id: 11, text: 'Coir', order: 1, vote_count: 1 },
      ],
    });
    rerender(<PollCard poll={refetchedPoll} onVote={vi.fn()} canVote />);

    expect(screen.getByText('3 (75%)')).toBeInTheDocument();
    expect(screen.getByText(/4 votes/i)).toBeInTheDocument();
  });

  it('a same-thread refresh after a successful vote reflects the vote it fetched, not a stale one', async () => {
    // The trap the resync effect must avoid: after `handleVote` sets
    // `current` from the server's response, an UNRELATED refetch (new
    // `poll` prop, e.g. block/unblock) arrives. It's safe to resync to that
    // new prop only because the refetch itself now includes this viewer's
    // vote — asserted here, not assumed.
    const votedPoll = makePoll({
      my_vote_option_ids: [10],
      total_votes: 1,
      options: [
        { id: 10, text: 'Peat', order: 0, vote_count: 1 },
        { id: 11, text: 'Coir', order: 1, vote_count: 0 },
      ],
    });
    const onVote = vi.fn().mockResolvedValue(votedPoll);
    const { rerender } = render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));
    expect(await screen.findByText('your vote')).toBeInTheDocument();

    // The refetch reflects the same vote, plus someone else's in the interim.
    const refetchedPoll = makePoll({
      my_vote_option_ids: [10],
      total_votes: 2,
      options: [
        { id: 10, text: 'Peat', order: 0, vote_count: 1 },
        { id: 11, text: 'Coir', order: 1, vote_count: 1 },
      ],
    });
    rerender(<PollCard poll={refetchedPoll} onVote={onVote} canVote />);

    expect(screen.getByText('your vote')).toBeInTheDocument();
    expect(screen.getByText(/2 votes/i)).toBeInTheDocument();
  });

  it('applies a refetch that arrived while a vote was in flight once that vote fails (F136)', async () => {
    let rejectVote: (err: Error) => void = () => {};
    const onVote = vi.fn(
      () =>
        new Promise<ThreadPoll>((_, reject) => {
          rejectVote = reject;
        })
    );
    const { rerender } = render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));
    // A socket-reconnect refetch lands mid-vote with other members' votes.
    const refetchedPoll = makePoll({
      total_votes: 3,
      options: [
        { id: 10, text: 'Peat', order: 0, vote_count: 1 },
        { id: 11, text: 'Coir', order: 1, vote_count: 2 },
      ],
    });
    rerender(<PollCard poll={refetchedPoll} onVote={onVote} canVote />);
    expect(screen.getByText(/0 votes/i)).toBeInTheDocument();

    await act(async () => {
      rejectVote(new Error('Network down'));
    });

    expect(await screen.findByRole('alert')).toHaveTextContent(/network down/i);
    expect(screen.getByText(/3 votes/i)).toBeInTheDocument();
  });

  it('keeps a successful vote result over a pre-vote refetch that arrived mid-vote (F136)', async () => {
    let resolveVote: (poll: ThreadPoll) => void = () => {};
    const onVote = vi.fn(
      () =>
        new Promise<ThreadPoll>((resolve) => {
          resolveVote = resolve;
        })
    );
    const { rerender } = render(<PollCard poll={makePoll()} onVote={onVote} canVote />);

    await userEvent.click(screen.getByRole('button', { name: 'Peat' }));
    // Fetched before the vote committed, so it lacks this viewer's ballot.
    rerender(<PollCard poll={makePoll({ total_votes: 0 })} onVote={onVote} canVote />);

    await act(async () => {
      resolveVote(
        makePoll({
          my_vote_option_ids: [10],
          total_votes: 1,
          options: [
            { id: 10, text: 'Peat', order: 0, vote_count: 1 },
            { id: 11, text: 'Coir', order: 1, vote_count: 0 },
          ],
        })
      );
    });

    expect(screen.getByText('your vote')).toBeInTheDocument();
    expect(screen.getByText(/1 vote\b/i)).toBeInTheDocument();
  });

  describe('multi-choice (todo 349)', () => {
    it('offers checkboxes and a single Vote button, disabled until something is picked', () => {
      render(<PollCard poll={makeMultiPoll()} onVote={vi.fn()} canVote />);

      expect(screen.getByText('Pick up to 2.')).toBeInTheDocument();
      expect(screen.getAllByRole('checkbox')).toHaveLength(3);
      expect(screen.queryByRole('button', { name: 'Aphids' })).not.toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Vote' })).toBeDisabled();
    });

    it('caps the ballot at max_choices while keeping the capped box focusable and described', async () => {
      render(<PollCard poll={makeMultiPoll()} onVote={vi.fn()} canVote />);

      await userEvent.click(screen.getByRole('checkbox', { name: 'Aphids' }));
      await userEvent.click(screen.getByRole('checkbox', { name: 'Mites' }));

      const scale = screen.getByRole('checkbox', { name: 'Scale' });
      // aria-disabled, not `disabled`: still in the tab order, still
      // described by the cap hint — clicking it just does nothing.
      expect(scale).toHaveAttribute('aria-disabled', 'true');
      expect(scale).not.toBeDisabled();
      expect(scale).toHaveAccessibleDescription('Pick up to 2.');
      await userEvent.click(scale);
      expect(scale).not.toBeChecked();
      // Unticking one re-opens the cap.
      await userEvent.click(screen.getByRole('checkbox', { name: 'Aphids' }));
      expect(scale).not.toHaveAttribute('aria-disabled');
      await userEvent.click(scale);
      expect(scale).toBeChecked();
    });

    it('submits the whole ballot as an array and shows every picked option as mine', async () => {
      const onVote = vi.fn().mockResolvedValue(
        makeMultiPoll({
          total_votes: 3,
          my_vote_option_ids: [20, 22],
          options: [
            { id: 20, text: 'Aphids', order: 0, vote_count: 3 },
            { id: 21, text: 'Mites', order: 1, vote_count: 1 },
            { id: 22, text: 'Scale', order: 2, vote_count: 2 },
          ],
        })
      );
      render(<PollCard poll={makeMultiPoll()} onVote={onVote} canVote />);

      await userEvent.click(screen.getByRole('checkbox', { name: 'Scale' }));
      await userEvent.click(screen.getByRole('checkbox', { name: 'Aphids' }));
      await userEvent.click(screen.getByRole('button', { name: 'Vote' }));

      // Click order, as ticked — the server sorts; the client just sends.
      expect(onVote).toHaveBeenCalledWith([22, 20]);
      // Totals are VOTERS, so option shares can sum past 100%.
      expect(await screen.findByText(/3 voters/i)).toBeInTheDocument();
      expect(screen.getByText('3 (100%)')).toBeInTheDocument();
      expect(screen.getByText('2 (67%)')).toBeInTheDocument();
      expect(screen.getAllByText('your vote')).toHaveLength(2);
      expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
    });

    it('shows results and no ballot once the viewer has voted in a multi-choice poll', () => {
      render(
        <PollCard
          poll={makeMultiPoll({ total_votes: 1, my_vote_option_ids: [21] })}
          onVote={vi.fn()}
          canVote
        />
      );

      expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Vote' })).not.toBeInTheDocument();
      expect(screen.getByText(/1 voter\b/i)).toBeInTheDocument();
      expect(screen.getByText(/your vote is final/i)).toBeInTheDocument();
    });
  });
});
