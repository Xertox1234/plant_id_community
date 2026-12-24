// web/src/pages/SettingsPage.test.tsx
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { render, screen, waitFor, act, fireEvent, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { AxiosError, type InternalAxiosRequestConfig } from 'axios';
import { BrowserRouter } from 'react-router-dom';
import { ThemeProvider } from '../contexts/ThemeContext';
import SettingsPage, {
  AccountNotificationSwitchesSection,
  EmailDigestSection,
  NotificationPreferencesSection,
  MyForumImagesSection,
} from './SettingsPage';
import * as forumService from '../services/forumService';
import * as profileService from '../services/profileService';
import type { UserProfile } from '../types/auth';
import type {
  ForumMyProfile,
  NotificationChannel,
  NotificationPreferences,
  NotificationVerb,
} from '../types/forum';

vi.mock('../services/forumService');
vi.mock('../services/profileService');
// DeleteAccountSection reads the signed-in email; these tests render without an AuthProvider.
vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: { email: 'jane@example.com' } }),
}));

// GET /auth/user/ as the account-wide switches section reads it (todo 620).
const accountProfile: UserProfile = {
  id: 1,
  username: 'jane',
  email: 'jane@example.com',
  first_name: 'Jane',
  last_name: 'Doe',
  display_name: 'Jane Doe',
  bio: '',
  location: '',
  website: '',
  email_notifications: true,
  forum_notifications: true,
};

// MyForumImagesSection (todo 374) renders on the settings page, so EVERY
// whole-page test now hits listMyForumImages. `mockReset: true` wipes values
// between tests, so this re-seeds each time; a describe wanting different data
// overrides it in its own beforeEach, which runs after this one.
beforeEach(() => {
  vi.mocked(forumService.listMyForumImages).mockResolvedValue({
    items: [],
    meta: { count: 0, next: null, previous: null },
  });
  // The account-wide switches section (todo 620) also renders on every
  // whole-page test.
  vi.mocked(profileService.fetchProfile).mockResolvedValue({ ...accountProfile });
});

// The resolved matrix as the API sends it (todo 343): ONLY the cells with a
// delivery path — push for every event, email for replies alone today. The
// keys say which cells exist. Deliberately mixed so "checked per the API" is
// a real assertion rather than "everything on".
const notificationMatrix: NotificationPreferences = {
  reply: { push: true, email: false },
  mention: { push: true },
  quote: { push: false },
  solution: { push: true },
};

// GET me/profile/ fixture (todos 340 + 343). Spread it per test — `mockReset: true`
// wipes mock values between tests, so every describe seeds its own.
const profileBase: Omit<ForumMyProfile, 'notification_preferences'> = {
  display_name: 'Jane Doe',
  bio: '',
  signature: '',
  title: '',
  trust_level: 1,
  post_count: 3,
  capabilities: { can_react: true, can_reply: true, can_create_topic: true },
  avatar: null,
  digest_frequency: 'off',
};
const myProfile: ForumMyProfile = { ...profileBase, notification_preferences: notificationMatrix };

/** A profile from a backend that predates todo 343 — no `notification_preferences`
 * key at all (web and backend deploy on separate pipelines). */
const legacyProfile: ForumMyProfile = { ...profileBase };

/** `myProfile` as the server returns it after merging `{ mention: { push: false } }`. */
const withMentionPushOff: ForumMyProfile = {
  ...myProfile,
  notification_preferences: { ...notificationMatrix, mention: { push: false } },
};

// Human labels the matrix renders — the accessible name of a cell is
// `${channel} for ${event}`.
const VERB_LABELS: Record<NotificationVerb, string> = {
  reply: 'Replies to topics you follow',
  mention: 'Mentions',
  quote: 'Quotes of your posts',
  solution: 'Answer accepted',
  // Todo 672: the new-topic row (push only).
  new_topic: 'New topics in forums you watch',
  // 2026-12-15: a moderator's decision on your held post (push only).
  post_approved: 'Your post was approved',
  post_rejected: 'Your post was not approved',
};
const CHANNEL_LABELS: Record<NotificationChannel, string> = { push: 'Push', email: 'Email' };

const renderPage = () =>
  render(
    <ThemeProvider>
      <BrowserRouter>
        <SettingsPage />
      </BrowserRouter>
    </ThemeProvider>
  );

/**
 * Every section fetches on mount. A whole-page test that asserts and returns
 * before those fetches land gets their state updates after it ends, outside
 * act() (todo 400 item 3). Wait for each section's settled state, with the
 * defaults the theme-control beforeEach seeds.
 */
const renderPageSettled = async () => {
  renderPage();
  expect(await screen.findByText("You haven't blocked anyone.")).toBeInTheDocument();
  expect(await screen.findByText("You haven't muted anyone.")).toBeInTheDocument();
  expect(await screen.findByLabelText('Frequency')).toHaveValue('off');
  expect(await screen.findByRole('checkbox', { name: 'Push for Mentions' })).toBeInTheDocument();
  expect(await screen.findByTestId('forum-images-empty')).toBeInTheDocument();
  expect(await screen.findByRole('switch', { name: /^Email notifications/ })).toBeChecked();
};

describe('SettingsPage theme controls', () => {
  beforeEach(() => {
    localStorage.clear();
    delete document.documentElement.dataset.density;
    delete document.documentElement.dataset.mode;
    // Default: no blocked/muted users and a digest-off profile, so the
    // theme-control tests below (which don't care about those sections) don't
    // hang on an unresolved auto-mocked promise.
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it('renders no palette controls', async () => {
    await renderPageSettled();
    expect(screen.queryByRole('button', { name: /loam/i })).toBeNull();
  });

  it('changing density applies it to <html>', async () => {
    await renderPageSettled();
    await userEvent.click(screen.getByRole('button', { name: /compact/i }));
    expect(document.documentElement).toHaveAttribute('data-density', 'compact');
  });

  it('dark toggle flips mode on <html>', async () => {
    await renderPageSettled();
    await userEvent.click(screen.getByRole('button', { name: /light/i }));
    expect(document.documentElement).toHaveAttribute('data-mode', 'light');
  });
});

describe('SettingsPage blocked users (todo 284/M9)', () => {
  beforeEach(() => {
    localStorage.clear();
    delete document.documentElement.dataset.density;
    delete document.documentElement.dataset.mode;
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it('shows an empty state when the caller has blocked no one', async () => {
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([]);

    renderPage();

    expect(await screen.findByText("You haven't blocked anyone.")).toBeInTheDocument();
  });

  it('lists blocked users, most recently blocked first (server order preserved)', async () => {
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([
      {
        username: 'noisy-neighbor',
        display_name: 'Noisy Neighbor',
        avatar: null,
        trust_level: 1,
        title: '',
        blocked_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
      {
        username: 'spammer',
        display_name: '',
        avatar: null,
        trust_level: null,
        title: '',
        blocked_at: new Date('2026-07-01T00:00:00Z').toISOString(),
      },
    ]);

    renderPage();

    expect(await screen.findByText('Noisy Neighbor')).toBeInTheDocument();
    // Falls back to username when display_name is empty.
    expect(screen.getByText('spammer')).toBeInTheDocument();
  });

  it('removes a row from the list when Unblock succeeds, without a refetch', async () => {
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([
      {
        username: 'noisy-neighbor',
        display_name: 'Noisy Neighbor',
        avatar: null,
        trust_level: 1,
        title: '',
        blocked_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
    ]);
    vi.mocked(forumService.unblockUser).mockResolvedValue(undefined);

    renderPage();

    await screen.findByText('Noisy Neighbor');
    await userEvent.click(screen.getByRole('button', { name: /unblock/i }));

    expect(forumService.unblockUser).toHaveBeenCalledWith('noisy-neighbor');
    expect(await screen.findByText("You haven't blocked anyone.")).toBeInTheDocument();
    // Only the initial mount call — removal is local, not a refetch.
    expect(forumService.fetchBlockedUsers).toHaveBeenCalledTimes(1);
  });

  it('surfaces an error and keeps the row when Unblock fails', async () => {
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([
      {
        username: 'noisy-neighbor',
        display_name: 'Noisy Neighbor',
        avatar: null,
        trust_level: 1,
        title: '',
        blocked_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
    ]);
    vi.mocked(forumService.unblockUser).mockRejectedValue(new Error('Failed to unblock user'));

    renderPage();

    await screen.findByText('Noisy Neighbor');
    await userEvent.click(screen.getByRole('button', { name: /unblock/i }));

    expect(await screen.findByText('Failed to unblock user')).toBeInTheDocument();
    expect(screen.getByText('Noisy Neighbor')).toBeInTheDocument();
  });
});

describe('SettingsPage muted users (todo 347)', () => {
  beforeEach(() => {
    localStorage.clear();
    delete document.documentElement.dataset.density;
    delete document.documentElement.dataset.mode;
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it('shows an empty state and explains that a mute is one-way', async () => {
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);

    renderPage();

    expect(await screen.findByText("You haven't muted anyone.")).toBeInTheDocument();
    expect(
      screen.getByText(/hides a member's posts and notifications from you only/i)
    ).toBeInTheDocument();
  });

  it('lists muted users in server order and removes a row when Unmute succeeds, without a refetch', async () => {
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([
      {
        username: 'chatty',
        display_name: 'Chatty Cathy',
        avatar: null,
        trust_level: 2,
        title: '',
        muted_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
      {
        username: 'loud',
        display_name: '',
        avatar: null,
        trust_level: null,
        title: '',
        muted_at: new Date('2026-07-01T00:00:00Z').toISOString(),
      },
    ]);
    vi.mocked(forumService.unmuteUser).mockResolvedValue(undefined);

    renderPage();

    expect(await screen.findByText('Chatty Cathy')).toBeInTheDocument();
    expect(screen.getByText('loud')).toBeInTheDocument(); // username fallback
    await userEvent.click(screen.getAllByRole('button', { name: /unmute/i })[0]);

    expect(forumService.unmuteUser).toHaveBeenCalledWith('chatty');
    await waitFor(() => expect(screen.queryByText('Chatty Cathy')).not.toBeInTheDocument());
    expect(screen.getByText('loud')).toBeInTheDocument();
    expect(forumService.fetchMutedUsers).toHaveBeenCalledTimes(1);
  });

  it('surfaces an error and keeps the row when Unmute fails', async () => {
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([
      {
        username: 'chatty',
        display_name: 'Chatty Cathy',
        avatar: null,
        trust_level: 2,
        title: '',
        muted_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
    ]);
    vi.mocked(forumService.unmuteUser).mockRejectedValue(new Error('Failed to unmute user'));

    renderPage();

    await screen.findByText('Chatty Cathy');
    await userEvent.click(screen.getByRole('button', { name: /unmute/i }));

    expect(await screen.findByText('Failed to unmute user')).toBeInTheDocument();
    expect(screen.getByText('Chatty Cathy')).toBeInTheDocument();
  });
});

describe('SettingsPage blocked/muted load failure (audit F133)', () => {
  beforeEach(() => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it.each([
    {
      label: 'blocked',
      fetch: () => vi.mocked(forumService.fetchBlockedUsers),
      other: () => vi.mocked(forumService.fetchMutedUsers),
      message: 'Failed to load blocked users',
      empty: "You haven't blocked anyone.",
    },
    {
      label: 'muted',
      fetch: () => vi.mocked(forumService.fetchMutedUsers),
      other: () => vi.mocked(forumService.fetchBlockedUsers),
      message: 'Failed to load muted users',
      empty: "You haven't muted anyone.",
    },
  ])('a failed $label load shows the error with Retry, not Loading forever', async (c) => {
    c.other().mockResolvedValue([]);
    c.fetch().mockRejectedValueOnce(new Error(c.message)).mockResolvedValue([]);

    renderPage();

    const errorLine = await screen.findByText(c.message);
    const retry = await screen.findByRole('button', { name: 'Retry' });
    expect(errorLine.parentElement).toContainElement(retry);
    await userEvent.click(retry);

    expect(await screen.findByText(c.empty)).toBeInTheDocument();
    expect(screen.queryByText(c.message)).not.toBeInTheDocument();
    expect(c.fetch()).toHaveBeenCalledTimes(2);
  });

  it('a later successful Unblock clears an earlier Unblock error', async () => {
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([
      {
        username: 'noisy-neighbor',
        display_name: 'Noisy Neighbor',
        avatar: null,
        trust_level: 1,
        title: '',
        blocked_at: new Date('2026-08-01T00:00:00Z').toISOString(),
      },
    ]);
    vi.mocked(forumService.unblockUser)
      .mockRejectedValueOnce(new Error('Failed to unblock user'))
      .mockResolvedValue(undefined);

    renderPage();

    await screen.findByText('Noisy Neighbor');
    await userEvent.click(screen.getByRole('button', { name: /unblock/i }));
    expect(await screen.findByText('Failed to unblock user')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: /unblock/i }));
    expect(await screen.findByText("You haven't blocked anyone.")).toBeInTheDocument();
    expect(screen.queryByText('Failed to unblock user')).not.toBeInTheDocument();
  });
});

describe('SettingsPage section headings (audit F135)', () => {
  beforeEach(() => {
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it('every section title is an h2 that names its section landmark', async () => {
    await renderPageSettled();
    const titles = [
      'Appearance',
      'Density',
      'Account-wide switches',
      'Email digest',
      'Notifications',
      'Browser notifications',
      'Live updates',
      'Blocked users',
      'Muted users',
      'Your forum photos',
      'Delete account',
    ];
    for (const title of titles) {
      expect(screen.getByRole('heading', { level: 2, name: title })).toBeInTheDocument();
      expect(screen.getByRole('region', { name: title })).toBeInTheDocument();
    }
  });
});

// The two profile-backed sections are rendered STANDALONE below: each owns
// its profile fetch, so the call counts and the `mockResolvedValueOnce`
// chains are that section's alone and cannot depend on where it sits in the
// page's JSX. The page-level smoke test at the end covers composition.
describe('EmailDigestSection (todo 340)', () => {
  it('renders the section copy and the current frequency from the API', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({
      ...myProfile,
      digest_frequency: 'weekly',
    });

    render(<EmailDigestSection />);

    expect(screen.getByText('Email digest')).toBeInTheDocument();
    expect(screen.getByText(/off by default/i)).toBeInTheDocument();
    // No control until the profile has loaded.
    expect(screen.queryByLabelText('Frequency')).toBeNull();

    const select = await screen.findByLabelText('Frequency');
    expect(select).toHaveValue('weekly');
    expect(screen.getByRole('option', { name: 'Off' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'Weekly' })).toBeInTheDocument();
    expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(1);
  });

  it('saves a change and announces "Saved" in the always-mounted live region', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    vi.mocked(forumService.updateMyForumProfile).mockResolvedValue({
      ...myProfile,
      digest_frequency: 'weekly',
    });

    const { container } = render(<EmailDigestSection />);
    // Present from the very first paint — before the profile has even loaded —
    // so it cannot live inside the loading/loaded conditional.
    const regionBeforeLoad = container.querySelector('#digest-frequency-status');
    expect(regionBeforeLoad).not.toBeNull();
    const select = await screen.findByLabelText('Frequency');
    expect(select).toHaveValue('off');

    // The region is present and EMPTY before the change — a `findByText('Saved')`
    // after the fact would pass for a conditionally mounted node too, which is
    // the anti-pattern a live region exists to avoid (docs/rules/react.md).
    const region = container.querySelector('#digest-frequency-status');
    expect(region).not.toBeNull();
    expect(region).toBe(regionBeforeLoad); // the same node survived the load
    expect(region).toHaveAttribute('aria-live', 'polite');
    expect(region).toHaveClass('sr-only');
    expect(region?.textContent).toBe('');

    await userEvent.selectOptions(select, 'weekly');

    await waitFor(() =>
      expect(forumService.updateMyForumProfile).toHaveBeenCalledWith({ digest_frequency: 'weekly' })
    );
    await waitFor(() => expect(region).toHaveTextContent('Saved'));
    expect(region).not.toHaveClass('sr-only');
    // Same node — the text swapped inside it; nothing was remounted.
    expect(container.querySelector('#digest-frequency-status')).toBe(region);
    expect(select).toHaveValue('weekly');
    expect(select).toBeEnabled();
  });

  it('disables the control while a save is in flight and re-enables it after', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    let resolveSave: ((profile: ForumMyProfile) => void) | null = null;
    vi.mocked(forumService.updateMyForumProfile).mockImplementation(
      () =>
        new Promise<ForumMyProfile>((resolve) => {
          resolveSave = resolve;
        })
    );

    render(<EmailDigestSection />);
    const select = await screen.findByLabelText('Frequency');
    await userEvent.selectOptions(select, 'weekly');

    await waitFor(() => expect(select).toBeDisabled());
    expect(select).toHaveAttribute('aria-busy', 'true');
    expect(select).toHaveValue('weekly'); // optimistic while the save is pending
    // A second change while the first is in flight must not fire a second
    // PATCH (the control is disabled; the handler also guards).
    fireEvent.change(select, { target: { value: 'off' } });
    expect(forumService.updateMyForumProfile).toHaveBeenCalledTimes(1);

    await act(async () => {
      resolveSave?.({ ...myProfile, digest_frequency: 'weekly' });
    });

    await waitFor(() => expect(select).toBeEnabled());
    expect(select).toHaveFocus(); // refocused after the disable/enable cycle
    expect(select).not.toHaveAttribute('aria-busy');
    expect(select).toHaveValue('weekly');
  });

  it('reverts to the last saved value and shows the error when the save fails', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    // authenticatedFetch's own fallback message for an unreadable error body.
    vi.mocked(forumService.updateMyForumProfile).mockRejectedValue(new Error('Request failed'));

    const { container } = render(<EmailDigestSection />);
    const select = await screen.findByLabelText('Frequency');
    await userEvent.selectOptions(select, 'weekly');

    const region = container.querySelector('#digest-frequency-status');
    await waitFor(() => expect(region).toHaveTextContent('Request failed'));
    expect(region).toHaveClass('text-error');
    expect(select).toHaveValue('off');
    expect(select).toBeEnabled();
  });

  it('shows the load error with a Retry button that refetches', async () => {
    vi.mocked(forumService.fetchMyForumProfile)
      .mockRejectedValueOnce(new Error('Request failed'))
      .mockResolvedValueOnce({ ...myProfile, digest_frequency: 'weekly' });

    render(<EmailDigestSection />);

    expect(await screen.findByText('Request failed')).toBeInTheDocument();
    expect(screen.queryByLabelText('Frequency')).toBeNull();

    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));

    // The SECOND response is what renders — a refetch happened.
    expect(await screen.findByLabelText('Frequency')).toHaveValue('weekly');
    expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(2);
    expect(screen.queryByText('Request failed')).toBeNull();
    expect(screen.queryByRole('button', { name: 'Retry' })).toBeNull();
  });
});

describe('NotificationPreferencesSection (todo 343)', () => {
  const cell = (verb: NotificationVerb, channel: NotificationChannel) =>
    screen.getByRole('checkbox', { name: `${CHANNEL_LABELS[channel]} for ${VERB_LABELS[verb]}` });

  it('shows the moderation-decision rows, push only, when the API sends them (2026-12-15)', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({
      ...myProfile,
      notification_preferences: {
        ...notificationMatrix,
        post_approved: { push: true },
        post_rejected: { push: false },
      },
    });

    render(<NotificationPreferencesSection />);

    expect(
      await screen.findByRole('checkbox', { name: 'Push for Your post was approved' })
    ).toBeChecked();
    expect(cell('post_rejected', 'push')).not.toBeChecked();
    for (const verb of ['post_approved', 'post_rejected'] as const) {
      expect(screen.queryByRole('checkbox', { name: `Email for ${VERB_LABELS[verb]}` })).toBeNull();
    }
    expect(screen.getAllByRole('rowheader').map((th) => th.textContent)).toEqual([
      VERB_LABELS.reply,
      VERB_LABELS.mention,
      VERB_LABELS.quote,
      VERB_LABELS.solution,
      VERB_LABELS.post_approved,
      VERB_LABELS.post_rejected,
    ]);
  });

  it('renders a labelled cell for every event × channel the API sent, checked per the fixture, and "—" where it did not', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });

    render(<NotificationPreferencesSection />);

    expect(screen.getByText('Notifications')).toBeInTheDocument();
    expect(screen.getByText(/in-app notifications are always on/i)).toBeInTheDocument();
    // No cells until the profile has loaded.
    expect(screen.queryByRole('checkbox')).toBeNull();

    expect(await screen.findByRole('checkbox', { name: 'Push for Mentions' })).toBeChecked();
    // 4 push cells + the one email cell the API sent (reply) — nothing else.
    expect(screen.getAllByRole('checkbox')).toHaveLength(5);
    const matrix = Object.entries(notificationMatrix) as [
      NotificationVerb,
      Partial<Record<NotificationChannel, boolean>>,
    ][];
    for (const [verb, channels] of matrix) {
      for (const [channel, on] of Object.entries(channels) as [NotificationChannel, boolean][]) {
        const box = cell(verb, channel);
        if (on) expect(box).toBeChecked();
        else expect(box).not.toBeChecked();
        expect(box).toBeEnabled();
      }
    }
    // The three email cells the API did NOT send (mention, quote, solution)
    // are a muted dash for sighted users and "Not available" for a screen
    // reader — never a checkbox the server would 400 on.
    for (const verb of ['mention', 'quote', 'solution'] as const) {
      expect(screen.queryByRole('checkbox', { name: `Email for ${VERB_LABELS[verb]}` })).toBeNull();
    }
    const dashes = screen.getAllByText('—');
    expect(dashes).toHaveLength(3);
    for (const dash of dashes) expect(dash).toHaveAttribute('aria-hidden', 'true');
    const unavailable = screen.getAllByText('Not available');
    expect(unavailable).toHaveLength(3);
    for (const note of unavailable) expect(note).toHaveClass('sr-only');
    expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(1);
  });

  it('exposes the grid as a table: sr-only caption, scoped column and row headers', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });

    render(<NotificationPreferencesSection />);
    await screen.findByRole('checkbox', { name: 'Push for Mentions' });

    // The caption is the table's accessible name.
    const table = screen.getByRole('table', { name: 'Notification channels by event' });
    const caption = table.querySelector('caption');
    expect(caption).toHaveTextContent('Notification channels by event');
    expect(caption).toHaveClass('sr-only');

    const columns = screen.getAllByRole('columnheader');
    expect(columns.map((th) => th.textContent)).toEqual(['Event', 'Push', 'Email']);
    for (const th of columns) expect(th).toHaveAttribute('scope', 'col');

    const rows = screen.getAllByRole('rowheader');
    expect(rows.map((th) => th.textContent)).toEqual([
      VERB_LABELS.reply,
      VERB_LABELS.mention,
      VERB_LABELS.quote,
      VERB_LABELS.solution,
    ]);
    for (const th of rows) expect(th).toHaveAttribute('scope', 'row');
  });

  it('toggling a cell PATCHes exactly that cell and announces "Saved" in the always-mounted live region', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    vi.mocked(forumService.updateMyForumProfile).mockResolvedValue(withMentionPushOff);

    const { container } = render(<NotificationPreferencesSection />);
    // Present from the very first paint — before the profile has even loaded —
    // so it cannot live inside the loading/loaded conditional.
    const regionBeforeLoad = container.querySelector('#notification-preferences-status');
    expect(regionBeforeLoad).not.toBeNull();
    const box = await screen.findByRole('checkbox', { name: 'Push for Mentions' });
    expect(box).toBeChecked();

    // Present and EMPTY before the toggle (docs/rules/react.md).
    const region = container.querySelector('#notification-preferences-status');
    expect(region).toBe(regionBeforeLoad); // the same node survived the load
    expect(region).toHaveAttribute('aria-live', 'polite');
    expect(region).toHaveClass('sr-only');
    expect(region?.textContent).toBe('');

    await userEvent.click(box);

    await waitFor(() =>
      expect(forumService.updateMyForumProfile).toHaveBeenCalledWith({
        notification_preferences: { mention: { push: false } },
      })
    );
    // Exactly one PATCH, carrying ONLY the toggled cell — not the row, not the matrix.
    expect(vi.mocked(forumService.updateMyForumProfile).mock.calls).toStrictEqual([
      [{ notification_preferences: { mention: { push: false } } }],
    ]);
    await waitFor(() => expect(region).toHaveTextContent('Saved'));
    expect(region).not.toHaveClass('sr-only');
    // Same node — the text swapped inside it; nothing was remounted.
    expect(container.querySelector('#notification-preferences-status')).toBe(region);
    expect(box).not.toBeChecked();
    expect(box).toBeEnabled();
    // Every other cell is untouched.
    expect(cell('reply', 'email')).not.toBeChecked();
    expect(cell('quote', 'push')).not.toBeChecked();
    expect(cell('reply', 'push')).toBeChecked();
  });

  it('reverts the cell and shows the error in the live region when the save fails', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    // authenticatedFetch's own fallback message for an unreadable error body.
    vi.mocked(forumService.updateMyForumProfile).mockRejectedValue(new Error('Request failed'));

    const { container } = render(<NotificationPreferencesSection />);
    const box = await screen.findByRole('checkbox', { name: 'Push for Mentions' });
    expect(box).toBeChecked();
    await userEvent.click(box);

    const region = container.querySelector('#notification-preferences-status');
    await waitFor(() => expect(region).toHaveTextContent('Request failed'));
    expect(region).toHaveClass('text-error');
    expect(box).toBeChecked(); // back to the last SAVED value
    expect(box).toBeEnabled();
    expect(cell('reply', 'push')).toBeChecked(); // a neighbouring cell never moved
  });

  it('disables every cell while a save is in flight, ignores a second toggle, and refocuses the toggled cell after', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    let resolveSave: ((profile: ForumMyProfile) => void) | null = null;
    vi.mocked(forumService.updateMyForumProfile).mockImplementation(
      () =>
        new Promise<ForumMyProfile>((resolve) => {
          resolveSave = resolve;
        })
    );

    render(<NotificationPreferencesSection />);
    const box = await screen.findByRole('checkbox', { name: 'Push for Mentions' });
    await userEvent.click(box);

    await waitFor(() => expect(box).toBeDisabled());
    for (const each of screen.getAllByRole('checkbox')) expect(each).toBeDisabled();
    expect(box).toHaveAttribute('aria-busy', 'true');
    expect(box).not.toBeChecked(); // optimistic while the save is pending
    // A second toggle while the first is in flight must not fire a second
    // PATCH (the cells are disabled; the handler also guards).
    fireEvent.click(cell('reply', 'email'));
    expect(forumService.updateMyForumProfile).toHaveBeenCalledTimes(1);

    await act(async () => {
      resolveSave?.(withMentionPushOff);
    });

    await waitFor(() => expect(box).toBeEnabled());
    for (const each of screen.getAllByRole('checkbox')) expect(each).toBeEnabled();
    expect(box).toHaveFocus(); // refocused after the disable/enable cycle
    expect(box).not.toHaveAttribute('aria-busy');
    expect(box).not.toBeChecked();
    expect(cell('reply', 'email')).not.toBeChecked(); // the ignored toggle left it alone
  });

  it('leaves focus where the user put it when they moved on before the save resolved', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
    let resolveSave: ((profile: ForumMyProfile) => void) | null = null;
    vi.mocked(forumService.updateMyForumProfile).mockImplementation(
      () =>
        new Promise<ForumMyProfile>((resolve) => {
          resolveSave = resolve;
        })
    );

    // Something focusable OUTSIDE the section, as the rest of the page is.
    render(
      <>
        <NotificationPreferencesSection />
        <button type="button">Elsewhere</button>
      </>
    );
    const box = await screen.findByRole('checkbox', { name: 'Push for Mentions' });
    await userEvent.click(box);
    await waitFor(() => expect(box).toBeDisabled());

    const elsewhere = screen.getByRole('button', { name: 'Elsewhere' });
    elsewhere.focus();
    expect(elsewhere).toHaveFocus();

    await act(async () => {
      resolveSave?.(withMentionPushOff);
    });

    await waitFor(() => expect(box).toBeEnabled());
    expect(elsewhere).toHaveFocus(); // not yanked back to the cell
    expect(box).not.toHaveFocus();
  });

  it('shows the load error with a Retry button that refetches', async () => {
    vi.mocked(forumService.fetchMyForumProfile)
      .mockRejectedValueOnce(new Error('Request failed'))
      .mockResolvedValueOnce(withMentionPushOff);

    render(<NotificationPreferencesSection />);

    expect(await screen.findByText('Request failed')).toBeInTheDocument();
    expect(screen.queryByRole('checkbox')).toBeNull();

    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));

    // The SECOND response is what renders (mention push off) — a refetch happened.
    expect(await screen.findByRole('checkbox', { name: 'Push for Mentions' })).not.toBeChecked();
    expect(screen.getAllByRole('checkbox')).toHaveLength(5);
    expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(2);
    expect(screen.queryByText('Request failed')).toBeNull();
    expect(screen.queryByRole('button', { name: 'Retry' })).toBeNull();
  });

  it.each([
    ['absent (backend predates the field)', legacyProfile],
    [
      'not an object',
      { ...myProfile, notification_preferences: null as unknown as NotificationPreferences },
    ],
  ])(
    'treats a profile whose matrix is %s as a load failure — message + Retry, no cells, no crash',
    async (_label, profile) => {
      vi.mocked(forumService.fetchMyForumProfile)
        .mockResolvedValueOnce(profile)
        .mockResolvedValueOnce({ ...myProfile });

      expect(() => render(<NotificationPreferencesSection />)).not.toThrow();

      expect(
        await screen.findByText('Notification preferences are not available yet.')
      ).toBeInTheDocument();
      expect(screen.queryByRole('checkbox')).toBeNull();
      expect(screen.queryByRole('table')).toBeNull();

      // Retry is the way out once the backend catches up.
      await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
      expect(await screen.findByRole('checkbox', { name: 'Push for Mentions' })).toBeChecked();
      expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(2);
      expect(screen.queryByText('Notification preferences are not available yet.')).toBeNull();
    }
  );
});

describe('Important-event email and quiet hours (todo 624)', () => {
  // The matrix a todo-624 backend sends: email exists for every event, and
  // is off by default for mentions, quotes and accepted answers.
  const fullMatrix: NotificationPreferences = {
    reply: { push: true, email: true },
    mention: { push: true, email: false },
    quote: { push: true, email: false },
    solution: { push: true, email: false },
  };
  const quietProfile: ForumMyProfile = {
    ...profileBase,
    notification_preferences: fullMatrix,
    quiet_hours_enabled: false,
    quiet_hours_start: '22:00',
    quiet_hours_end: '07:00',
    time_zone: '',
  };

  beforeEach(() => {
    vi.spyOn(Intl, 'DateTimeFormat').mockImplementation(
      () =>
        ({
          resolvedOptions: () => ({ timeZone: 'America/Denver' }),
        }) as unknown as Intl.DateTimeFormat
    );
  });
  afterEach(() => {
    vi.mocked(Intl.DateTimeFormat).mockRestore();
  });

  it('offers mention, quote and accepted-answer email, off, and saves one cell', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...quietProfile });
    vi.mocked(forumService.updateMyForumProfile).mockResolvedValue({
      ...quietProfile,
      notification_preferences: { ...fullMatrix, mention: { push: true, email: true } },
    });

    render(<NotificationPreferencesSection />);

    const mentionEmail = await screen.findByRole('checkbox', { name: 'Email for Mentions' });
    expect(mentionEmail).not.toBeChecked();
    expect(
      screen.getByRole('checkbox', { name: 'Email for Quotes of your posts' })
    ).not.toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Email for Answer accepted' })).not.toBeChecked();
    expect(screen.getAllByRole('checkbox')).toHaveLength(8);
    expect(screen.queryByText('—')).toBeNull();
    expect(
      screen.getByText(/a mention in a topic you follow sends one email/i)
    ).toBeInTheDocument();

    await userEvent.click(mentionEmail);

    expect(vi.mocked(forumService.updateMyForumProfile).mock.calls).toStrictEqual([
      [{ notification_preferences: { mention: { email: true } } }],
    ]);
    await waitFor(() => expect(mentionEmail).toBeChecked());
  });

  it('shows quiet hours off, with the zone in effect, and the times disabled', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...quietProfile });

    render(<NotificationPreferencesSection />);

    const toggle = await screen.findByRole('switch', { name: 'Quiet hours' });
    expect(toggle).not.toBeChecked();
    expect(screen.getByLabelText('From')).toHaveValue('22:00');
    expect(screen.getByLabelText('Until')).toHaveValue('07:00');
    expect(screen.getByLabelText('From')).toBeDisabled();
    // No zone stored yet: the server uses UTC, and the page says so.
    expect(screen.getByText(/Times are in UTC\./)).toBeInTheDocument();
    expect(screen.getByText(/security email always sends/i)).toBeInTheDocument();
  });

  it('turning quiet hours on reports this device zone, then edits a time', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...quietProfile });
    const on = { ...quietProfile, quiet_hours_enabled: true, time_zone: 'America/Denver' };
    vi.mocked(forumService.updateMyForumProfile)
      .mockResolvedValueOnce(on)
      .mockResolvedValueOnce({ ...on, quiet_hours_start: '21:30' });

    render(<NotificationPreferencesSection />);
    await userEvent.click(await screen.findByRole('switch', { name: 'Quiet hours' }));

    await waitFor(() =>
      expect(screen.getByText(/Times are in America\/Denver\./)).toBeInTheDocument()
    );
    expect(screen.getByRole('switch', { name: 'Quiet hours' })).toBeChecked();
    const from = screen.getByLabelText('From');
    expect(from).toBeEnabled();

    // A native time input changes once per segment: the hour, then the
    // minutes. Nothing saves until the field is left, and it keeps focus and
    // stays enabled throughout (review round 1, PR #1132).
    from.focus();
    fireEvent.change(from, { target: { value: '21:00' } });
    fireEvent.change(from, { target: { value: '21:30' } });
    expect(from).toHaveFocus();
    expect(from).toBeEnabled();
    expect(vi.mocked(forumService.updateMyForumProfile)).toHaveBeenCalledTimes(1);

    fireEvent.blur(from);

    await waitFor(() => expect(from).toHaveValue('21:30'));
    expect(vi.mocked(forumService.updateMyForumProfile).mock.calls).toStrictEqual([
      [{ quiet_hours_enabled: true, time_zone: 'America/Denver' }],
      [{ quiet_hours_start: '21:30', time_zone: 'America/Denver' }],
    ]);
  });

  it('keeps the switch focused during a save and sends a time left mid-save after it', async () => {
    const on = { ...quietProfile, quiet_hours_enabled: true, time_zone: 'America/Denver' };
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...quietProfile });
    let land: (value: ForumMyProfile) => void = () => {};
    vi.mocked(forumService.updateMyForumProfile)
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            land = resolve;
          })
      )
      .mockResolvedValueOnce({ ...on, quiet_hours_end: '06:30' });

    render(<NotificationPreferencesSection />);
    const toggle = await screen.findByRole('switch', { name: 'Quiet hours' });
    toggle.focus();
    await userEvent.click(toggle);

    // In flight: still focusable and focused, announced as unavailable, and a
    // second click sends nothing (review round 2, PR #1132).
    expect(toggle).toHaveAttribute('aria-disabled', 'true');
    expect(toggle).toBeEnabled();
    expect(toggle).toHaveFocus();
    fireEvent.click(toggle);
    expect(vi.mocked(forumService.updateMyForumProfile)).toHaveBeenCalledTimes(1);

    // A time left while that save is in flight is kept, then sent.
    const until = screen.getByLabelText('Until');
    fireEvent.change(until, { target: { value: '06:30' } });
    fireEvent.blur(until);
    expect(until).toHaveValue('06:30');
    expect(vi.mocked(forumService.updateMyForumProfile)).toHaveBeenCalledTimes(1);

    await act(async () => land(on));

    await waitFor(() =>
      expect(vi.mocked(forumService.updateMyForumProfile).mock.calls).toStrictEqual([
        [{ quiet_hours_enabled: true, time_zone: 'America/Denver' }],
        [{ quiet_hours_end: '06:30', time_zone: 'America/Denver' }],
      ])
    );
    await waitFor(() => expect(until).toHaveValue('06:30'));
  });

  it('a time left unchanged, or out of range, saves nothing', async () => {
    const on = { ...quietProfile, quiet_hours_enabled: true, time_zone: 'America/Denver' };
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue(on);

    render(<NotificationPreferencesSection />);
    const until = await screen.findByLabelText('Until');
    fireEvent.change(until, { target: { value: '07:00' } });
    fireEvent.blur(until);
    fireEvent.change(until, { target: { value: '' } });
    fireEvent.blur(until);

    expect(until).toHaveValue('07:00');
    expect(vi.mocked(forumService.updateMyForumProfile)).not.toHaveBeenCalled();
  });

  it('reverts quiet hours and shows the error when the save fails', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...quietProfile });
    vi.mocked(forumService.updateMyForumProfile).mockRejectedValue(new Error('Request failed'));

    const { container } = render(<NotificationPreferencesSection />);
    const toggle = await screen.findByRole('switch', { name: 'Quiet hours' });
    await userEvent.click(toggle);

    const region = container.querySelector('#notification-preferences-status');
    await waitFor(() => expect(region).toHaveTextContent('Request failed'));
    expect(toggle).not.toBeChecked();
    expect(toggle).toBeEnabled();
  });

  it('offers no quiet hours to a backend that predates them', async () => {
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });

    render(<NotificationPreferencesSection />);
    await screen.findByRole('checkbox', { name: 'Push for Mentions' });

    expect(screen.queryByRole('switch', { name: 'Quiet hours' })).toBeNull();
  });
});

describe('SettingsPage composes the profile-backed sections', () => {
  beforeEach(() => {
    localStorage.clear();
    delete document.documentElement.dataset.density;
    delete document.documentElement.dataset.mode;
    vi.mocked(forumService.fetchBlockedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMutedUsers).mockResolvedValue([]);
    vi.mocked(forumService.fetchMyForumProfile).mockResolvedValue({ ...myProfile });
  });

  it('renders the digest and notification sections together, each with its own profile fetch', async () => {
    renderPage();

    expect(await screen.findByLabelText('Frequency')).toHaveValue('off');
    expect(await screen.findByRole('checkbox', { name: 'Push for Mentions' })).toBeChecked();
    expect(screen.getAllByRole('checkbox')).toHaveLength(5);
    // Section-owned state: one GET per profile-backed section, in whatever order.
    expect(forumService.fetchMyForumProfile).toHaveBeenCalledTimes(2);
  });
});

describe('MyForumImagesSection (todo 374)', () => {
  const img = (id: number) => ({
    id,
    url: `http://x/${id}.jpg`,
    alt: `photo ${id}`,
    decorative: false,
    width: 800,
    height: 600,
  });
  const page = (items: ReturnType<typeof img>[], next: string | null = null) => ({
    items,
    meta: { count: 0, next, previous: null },
  });

  beforeEach(() => {
    vi.mocked(forumService.listMyForumImages).mockResolvedValue(page([img(1), img(2)]));
    vi.mocked(forumService.deleteForumImage).mockResolvedValue(undefined);
  });

  it('lists the photos', async () => {
    render(<MyForumImagesSection />);
    await waitFor(() =>
      expect(screen.getAllByRole('button', { name: /^Delete photo/ })).toHaveLength(2)
    );
  });

  it('does NOT delete until the confirmation is accepted', async () => {
    render(<MyForumImagesSection />);
    const first = await screen.findByRole('button', { name: 'Delete photo 1: photo 1' });
    fireEvent.click(first);
    // Dialog is up; nothing has been sent yet.
    expect(await screen.findByRole('dialog')).toBeInTheDocument();
    expect(forumService.deleteForumImage).not.toHaveBeenCalled();
  });

  it('cancelling the confirmation deletes nothing', async () => {
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    fireEvent.click(await screen.findByRole('button', { name: /Cancel/i }));
    expect(forumService.deleteForumImage).not.toHaveBeenCalled();
    expect(screen.getAllByRole('button', { name: /^Delete photo/ })).toHaveLength(2);
  });

  it('confirming deletes that image and drops it from the grid', async () => {
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Delete' }));
    await waitFor(() => expect(forumService.deleteForumImage).toHaveBeenCalledWith(1));
    // Matched on the alt suffix, not the exact name: while pending the button
    // reads "Deleting photo 1: photo 1", which an exact match would count as
    // gone. (Not /photo 1/ either: names carry the grid position, so the
    // survivor becomes "photo 1: photo 2".)
    await waitFor(() =>
      expect(screen.queryByRole('button', { name: /: photo 1$/ })).not.toBeInTheDocument()
    );
    // The OTHER row survives: selected by name, which is what a screen reader
    // user has, not by array position.
    // Now first in the grid, so its position-based name moved up.
    expect(screen.getByRole('button', { name: 'Delete photo 1: photo 2' })).toBeInTheDocument();
  });

  // --- accessible names + the 404 path (todo 396) -----------------------------

  it('gives every per-photo Delete a distinct accessible name, untitled and duplicate-alt ones included', async () => {
    vi.mocked(forumService.listMyForumImages).mockResolvedValue(
      page([img(1), { ...img(2), alt: '' }, { ...img(3), alt: '' }, { ...img(4), alt: 'photo 1' }])
    );
    render(<MyForumImagesSection />);
    const names = (await screen.findAllByRole('button', { name: /^Delete/ })).map((b) =>
      b.getAttribute('aria-label')
    );
    expect(names).toEqual([
      'Delete photo 1: photo 1',
      'Delete untitled photo 2',
      'Delete untitled photo 3',
      // Same alt text as photo 1, still a different name.
      'Delete photo 4: photo 1',
    ]);
  });

  it('the confirmation names the photo it is about to delete', async () => {
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 2: photo 2' }));
    const dialog = await screen.findByRole('dialog');
    expect(dialog).toHaveTextContent('This removes photo 2: photo 2 from your library');
  });

  it('a 404 on delete means already gone: the row is dropped, no error shown', async () => {
    // Automocked class: assign back the status its no-op constructor never set.
    const gone = new forumService.ForumApiError('Not found.', 404);
    Object.assign(gone, { status: 404, message: 'Not found.' });
    vi.mocked(forumService.deleteForumImage).mockRejectedValue(gone);
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Delete' }));
    // Matched on the alt suffix, not the exact name: while pending the button
    // reads "Deleting photo 1: photo 1", which an exact match would count as
    // gone. (Not /photo 1/ either: names carry the grid position, so the
    // survivor becomes "photo 1: photo 2".)
    await waitFor(() =>
      expect(screen.queryByRole('button', { name: /: photo 1$/ })).not.toBeInTheDocument()
    );
    // Now first in the grid, so its position-based name moved up.
    expect(screen.getByRole('button', { name: 'Delete photo 1: photo 2' })).toBeInTheDocument();
    expect(screen.queryByText('Not found.')).not.toBeInTheDocument();
  });

  it('a 403 on delete keeps the row and reports it (only 404 means gone)', async () => {
    const denied = new forumService.ForumApiError('Not yours.', 403);
    Object.assign(denied, { status: 403, message: 'Not yours.' });
    vi.mocked(forumService.deleteForumImage).mockRejectedValue(denied);
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Delete' }));
    // Automocked class is not an Error, so the generic copy renders.
    expect(await screen.findByText('Failed to delete photo')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Delete photo 1: photo 1' })).toBeInTheDocument();
  });

  it('warns that the photo also disappears from posts already published', async () => {
    // The server fallback makes this SAFE, not invisible: the photo really does
    // vanish from live posts, and a user who does not expect that experiences
    // it as data loss.
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    expect(await screen.findByText(/any post you've already shared it in/i)).toBeInTheDocument();
  });

  it('a failed delete keeps the photo and reports it', async () => {
    vi.mocked(forumService.deleteForumImage).mockRejectedValue(new Error('nope'));
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: 'Delete photo 1: photo 1' }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Delete' }));
    expect(await screen.findByText('nope')).toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: /^Delete photo/ })).toHaveLength(2);
  });

  it('an empty library says so rather than looking like a failure', async () => {
    vi.mocked(forumService.listMyForumImages).mockResolvedValue(page([]));
    render(<MyForumImagesSection />);
    expect(await screen.findByTestId('forum-images-empty')).toBeInTheDocument();
  });

  it('a 403 says "not a forum member", not "no photos"', async () => {
    // `vi.mock(path)` automocks the CLASS too: `instanceof` still holds (the
    // prototype chain survives) but the constructor body is replaced by a
    // no-op, so `status` is never assigned and the component's
    // `err.status === 403` check would silently take the generic-error branch.
    // Assigning it back is what makes this test exercise the 403 path rather
    // than pass for the wrong reason.
    const forbidden = new forumService.ForumApiError('nope', 403);
    Object.assign(forbidden, { status: 403 });
    vi.mocked(forumService.listMyForumImages).mockRejectedValue(forbidden);
    render(<MyForumImagesSection />);
    expect(await screen.findByTestId('forum-images-forbidden')).toBeInTheDocument();
    expect(screen.queryByTestId('forum-images-empty')).not.toBeInTheDocument();
  });

  it('a NON-403 load failure is a failure, not "not a forum member"', async () => {
    // The picker has this test; the settings copy of the identical logic did
    // not, so deleting `&& err.status === 403` left the whole suite green.
    // Two automock facts, both measured rather than assumed. The constructor is
    // a no-op, so `status` must be assigned back (as in the 403 test above) --
    // AND the automocked class is NOT an Error subclass (`instanceof Error` is
    // false), so the component takes its non-Error fallback message rather than
    // `err.message`. A real 500 in production IS an Error and shows its message;
    // what this test pins is the branch, which is the part that was unpinned.
    const boom = new forumService.ForumApiError('boom', 500);
    Object.assign(boom, { status: 500, message: 'boom' });
    vi.mocked(forumService.listMyForumImages).mockRejectedValue(boom);
    render(<MyForumImagesSection />);
    expect(await screen.findByText(/Failed to load your photos/i)).toBeInTheDocument();
    expect(screen.queryByTestId('forum-images-forbidden')).not.toBeInTheDocument();
    expect(screen.queryByTestId('forum-images-empty')).not.toBeInTheDocument();
  });

  it('a plain Error (no status) is reported too, not swallowed', async () => {
    vi.mocked(forumService.listMyForumImages).mockRejectedValue(new Error('offline'));
    render(<MyForumImagesSection />);
    expect(await screen.findByText('offline')).toBeInTheDocument();
    expect(screen.queryByTestId('forum-images-forbidden')).not.toBeInTheDocument();
  });

  it('offers Load more only when the server sent a next cursor', async () => {
    render(<MyForumImagesSection />);
    await screen.findAllByRole('button', { name: /^Delete photo/ });
    expect(screen.queryByRole('button', { name: /Load more/i })).not.toBeInTheDocument();
  });

  it('appends the next page instead of replacing the current one', async () => {
    // handleLoadMore had NO coverage at all — it could have been deleted
    // outright and this suite would have stayed green.
    vi.mocked(forumService.listMyForumImages)
      .mockResolvedValueOnce(page([img(1), img(2)], 'http://api/next'))
      .mockResolvedValueOnce(page([img(3)]));
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: /Load more/i }));
    await waitFor(() =>
      expect(screen.getAllByRole('button', { name: /^Delete photo/ })).toHaveLength(3)
    );
    expect(forumService.listMyForumImages).toHaveBeenLastCalledWith({ cursor: 'http://api/next' });
  });

  it('a failed Load more keeps the photos already on screen', async () => {
    vi.mocked(forumService.listMyForumImages)
      .mockResolvedValueOnce(page([img(1)], 'http://api/next'))
      .mockRejectedValueOnce(new Error('nope'));
    render(<MyForumImagesSection />);
    fireEvent.click(await screen.findByRole('button', { name: /Load more/i }));
    expect(await screen.findByText('nope')).toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: /^Delete photo/ })).toHaveLength(1);
  });
});

describe('AccountNotificationSwitchesSection (todo 620)', () => {
  // Todo 701: the per-person switch for email click and blog view records.
  describe('usage records', () => {
    const usageSwitch = () => screen.findByRole('switch', { name: /^Usage records/ });

    it('is not shown when the backend does not send it', async () => {
      vi.mocked(profileService.fetchProfile).mockResolvedValue(accountProfile);
      render(<AccountNotificationSwitchesSection />);
      await screen.findByRole('switch', { name: /^Email notifications/ });
      expect(screen.queryByRole('switch', { name: /^Usage records/ })).not.toBeInTheDocument();
    });

    it('shows the stored value and saves only that field', async () => {
      vi.mocked(profileService.fetchProfile).mockResolvedValue({
        ...accountProfile,
        usage_records: true,
      });
      vi.mocked(profileService.updateProfile).mockResolvedValue({
        ...accountProfile,
        usage_records: false,
      });
      render(<AccountNotificationSwitchesSection />);

      const toggle = await usageSwitch();
      expect(toggle).toBeChecked();
      fireEvent.click(toggle);

      await waitFor(() =>
        expect(profileService.updateProfile).toHaveBeenCalledWith({ usage_records: false })
      );
      await waitFor(async () => expect(await usageSwitch()).not.toBeChecked());
      // Off holds back no notification, so the "will not be delivered" note stays away.
      expect(screen.queryByText(/choices below will not be delivered/)).toBeNull();
    });
  });

  const emailSwitch = () => screen.findByRole('switch', { name: /^Email notifications/ });
  const forumSwitch = () => screen.findByRole('switch', { name: /^Forum notifications/ });

  it('shows both master switches as stored, with what "off" does', async () => {
    vi.mocked(profileService.fetchProfile).mockResolvedValue({
      ...accountProfile,
      forum_notifications: false,
    });

    render(<AccountNotificationSwitchesSection />);

    expect(await emailSwitch()).toBeChecked();
    expect(await forumSwitch()).not.toBeChecked();
    expect(screen.getByText(/the weekly digest included/)).toBeInTheDocument();
    expect(screen.getByText(/Security email .* always sends/)).toBeInTheDocument();
    // A master switch off explains why the choices below may not deliver.
    expect(
      screen.getByText(/some of the forum choices below will not be delivered/)
    ).toBeInTheDocument();
  });

  it('saves only the toggled field and announces "Saved"', async () => {
    vi.mocked(profileService.updateProfile).mockResolvedValue({
      ...accountProfile,
      email_notifications: false,
    });
    const { container } = render(<AccountNotificationSwitchesSection />);
    const region = container.querySelector('#account-switches-status');
    expect(region).not.toBeNull();

    await userEvent.click(await emailSwitch());

    await waitFor(() =>
      expect(profileService.updateProfile).toHaveBeenCalledWith({ email_notifications: false })
    );
    await waitFor(() => expect(region).toHaveTextContent('Saved'));
    expect(container.querySelector('#account-switches-status')).toBe(region);
    expect(await emailSwitch()).not.toBeChecked();
    expect(await emailSwitch()).not.toHaveAttribute('aria-disabled');
    expect(await emailSwitch()).toHaveFocus();
  });

  it('reverts to the last saved value and shows the error when the save fails', async () => {
    vi.mocked(profileService.updateProfile).mockRejectedValue(new Error('Server unavailable'));

    render(<AccountNotificationSwitchesSection />);
    await userEvent.click(await forumSwitch());

    expect(await screen.findByText('Server unavailable')).toBeInTheDocument();
    expect(await forumSwitch()).toBeChecked(); // back to the stored value
    expect(await forumSwitch()).not.toHaveAttribute('aria-disabled');
  });

  it('a 429 rolls the switch back and says to try again later (todo 651)', async () => {
    // What profileService rethrows through toHttpError: the server's message,
    // with the axios error (and its status) kept as the cause.
    const config = { headers: {} } as InternalAxiosRequestConfig;
    const throttled = new AxiosError(
      '429',
      AxiosError.ERR_BAD_REQUEST,
      config,
      {},
      {
        data: { message: 'Request was throttled. Expected available in 1200 seconds.' },
        status: 429,
        statusText: '',
        headers: {},
        config,
      }
    );
    vi.mocked(profileService.updateProfile).mockRejectedValue(
      new Error('Request was throttled. Expected available in 1200 seconds.', { cause: throttled })
    );

    render(<AccountNotificationSwitchesSection />);
    await userEvent.click(await emailSwitch());

    expect(
      await screen.findByText('Too many changes. Try again in a few minutes.')
    ).toBeInTheDocument();
    expect(screen.queryByText(/throttled/)).toBeNull();
    expect(await emailSwitch()).toBeChecked(); // rolled back to the stored value
    expect(await emailSwitch()).not.toHaveAttribute('aria-disabled');

    await userEvent.click(await forumSwitch());
    expect(
      await screen.findByText('Too many changes. Try again in a few minutes.')
    ).toBeInTheDocument();
    expect(await forumSwitch()).toBeChecked();
  });

  it('a save whose response omits a switch keeps that switch (todo 651)', async () => {
    // Deploy skew: the update answers without forum_notifications.
    const { forum_notifications: _f, ...partial } = accountProfile;
    vi.mocked(profileService.updateProfile).mockResolvedValue({
      ...partial,
      email_notifications: false,
    });

    render(<AccountNotificationSwitchesSection />);
    await userEvent.click(await emailSwitch());

    await waitFor(() => expect(screen.getByText('Saved')).toBeInTheDocument());
    expect(await emailSwitch()).not.toBeChecked();
    expect(await forumSwitch()).toBeChecked(); // still rendered, as stored
  });

  it('shows the persisted value after a reload, whichever client changed it', async () => {
    // Saved off here, then the page is reloaded: the server's state wins.
    vi.mocked(profileService.updateProfile).mockResolvedValue({
      ...accountProfile,
      forum_notifications: false,
    });
    const first = render(<AccountNotificationSwitchesSection />);
    await userEvent.click(await forumSwitch());
    await waitFor(() => expect(profileService.updateProfile).toHaveBeenCalledTimes(1));
    first.unmount();

    vi.mocked(profileService.fetchProfile).mockResolvedValue({
      ...accountProfile,
      forum_notifications: false,
    });
    const second = render(<AccountNotificationSwitchesSection />);
    expect(await forumSwitch()).not.toBeChecked();
    second.unmount();

    // Mobile turned it back on meanwhile; the next load shows that.
    vi.mocked(profileService.fetchProfile).mockResolvedValue({ ...accountProfile });
    render(<AccountNotificationSwitchesSection />);
    expect(await forumSwitch()).toBeChecked();
  });

  it('a backend without the fields is a load problem with Retry, not a guessed switch', async () => {
    const { email_notifications: _e, forum_notifications: _f, ...legacy } = accountProfile;
    vi.mocked(profileService.fetchProfile).mockResolvedValueOnce(legacy);

    render(<AccountNotificationSwitchesSection />);

    expect(await screen.findByText('Account switches are not available yet.')).toBeInTheDocument();
    expect(screen.queryByRole('switch')).toBeNull();
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await emailSwitch()).toBeChecked();
  });

  it('a failed load offers Retry', async () => {
    vi.mocked(profileService.fetchProfile).mockRejectedValueOnce(new Error('Offline'));

    render(<AccountNotificationSwitchesSection />);

    expect(await screen.findByText('Offline')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await forumSwitch()).toBeChecked();
  });
});
