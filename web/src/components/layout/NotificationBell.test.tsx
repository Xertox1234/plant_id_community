import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import NotificationBell from './NotificationBell';
import { UnreadNotificationsProvider } from '../../contexts/UnreadNotificationsContext';
import * as notificationService from '../../services/notificationService';
import * as messageService from '../../services/messageService';
import type { ForumNotification } from '../../types/notifications';

vi.mock('../../services/notificationService');
vi.mock('../../services/messageService');
vi.mock('../../contexts/AuthContext', () => ({
  useAuth: () => ({ isAuthenticated: true }),
}));

const mockNavigate = vi.fn();
vi.mock('react-router-dom', async () => {
  const actual = await vi.importActual('react-router-dom');
  return { ...actual, useNavigate: () => mockNavigate };
});

function renderBell() {
  return render(
    <MemoryRouter>
      <UnreadNotificationsProvider>
        <NotificationBell />
      </UnreadNotificationsProvider>
    </MemoryRouter>
  );
}

function makeNotification(overrides: Partial<ForumNotification> = {}): ForumNotification {
  return {
    id: 1,
    verb: 'reply',
    actor: { username: 'ada', display_name: 'Ada', avatar: null, trust_level: 0 },
    topic: {
      id: 10,
      slug: 'watering-tips',
      title: 'Watering Tips',
      board_id: 3,
      board_slug: 'plant-care',
    },
    post_id: null,
    quoted_post_id: null,
    created_at: '2026-07-14T00:00:00Z',
    read_at: null,
    ...overrides,
  };
}

describe('NotificationBell', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(0);
    vi.mocked(messageService.fetchUnreadConversationCount).mockResolvedValue(0);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [],
      next: null,
      previous: null,
    });
    vi.mocked(notificationService.markNotificationsRead).mockResolvedValue(0);
  });

  it('renders no badge when unread count is zero', async () => {
    renderBell();
    await waitFor(() => {
      expect(notificationService.fetchUnreadCount).toHaveBeenCalled();
    });
    expect(screen.queryByTestId('notification-badge')).not.toBeInTheDocument();
  });

  it('renders the unread count badge', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(3);
    renderBell();
    expect(await screen.findByTestId('notification-badge')).toHaveTextContent('3');
  });

  it('caps the badge display at "9+"', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(42);
    renderBell();
    expect(await screen.findByTestId('notification-badge')).toHaveTextContent('9+');
  });

  it('polls unread count on an interval', async () => {
    vi.useFakeTimers();
    try {
      renderBell();
      await vi.waitFor(() => {
        expect(notificationService.fetchUnreadCount).toHaveBeenCalledTimes(1);
      });
      await vi.advanceTimersByTimeAsync(30_000);
      expect(notificationService.fetchUnreadCount).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
    }
  });

  it('loads and displays notifications when opened', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(await screen.findByText('Ada replied to "Watering Tips"')).toBeInTheDocument();
  });

  it('renders a distinct label for a "mention" notification (todo 253 slice 4)', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification({ verb: 'mention' })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(await screen.findByText('Ada mentioned you in "Watering Tips"')).toBeInTheDocument();
    expect(screen.queryByText('Ada replied to "Watering Tips"')).not.toBeInTheDocument();
  });

  it('labels an accepted-answer ("solution") notification, not as a reply (web dead-code audit M1)', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification({ verb: 'solution', post_id: 55 })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(
      await screen.findByText('Ada accepted your answer in "Watering Tips"')
    ).toBeInTheDocument();
    expect(screen.queryByText('Ada replied to "Watering Tips"')).not.toBeInTheDocument();
  });

  it('shows an empty state when there are no notifications', async () => {
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(await screen.findByText('No notifications yet.')).toBeInTheDocument();
  });

  it('renders "[deleted]" when a notification has no actor', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification({ actor: null })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(await screen.findByText('Someone replied to "Watering Tips"')).toBeInTheDocument();
  });

  it('mark all read clears the unread badge and marks rows read', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    vi.mocked(notificationService.markNotificationsRead).mockResolvedValue(1);
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await screen.findByText('Ada replied to "Watering Tips"');

    await userEvent.click(screen.getByText('Mark all read'));

    expect(notificationService.markNotificationsRead).toHaveBeenCalledWith();
    await waitFor(() => {
      expect(screen.queryByTestId('notification-badge')).not.toBeInTheDocument();
    });
  });

  it('Escape from inside the dropdown closes it and returns focus to the bell (F59)', async () => {
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    renderBell();

    const bell = await screen.findByRole('button', { name: /notifications/i });
    await userEvent.click(bell);
    const row = await screen.findByText('Ada replied to "Watering Tips"');
    row.closest('button')!.focus();

    await userEvent.keyboard('{Escape}');

    expect(screen.queryByRole('region', { name: 'Notifications' })).not.toBeInTheDocument();
    expect(bell).toHaveFocus();
  });

  it('a successful mark all read moves focus to the bell, not to the page (F59)', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    vi.mocked(notificationService.markNotificationsRead).mockResolvedValue(1);
    renderBell();

    const bell = await screen.findByRole('button', { name: /notifications/i });
    await userEvent.click(bell);
    await screen.findByText('Ada replied to "Watering Tips"');

    await userEvent.click(screen.getByRole('button', { name: 'Mark all read' }));

    await waitFor(() => {
      expect(screen.queryByRole('button', { name: 'Mark all read' })).not.toBeInTheDocument();
    });
    expect(bell).toHaveFocus();
  });

  it('a failed mark all read is announced in a live region mounted before it (F59)', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    vi.mocked(notificationService.markNotificationsRead).mockRejectedValue(new Error('boom'));
    renderBell();

    await userEvent.click(await screen.findByRole('button', { name: /notifications/i }));
    await screen.findByText('Ada replied to "Watering Tips"');

    const status = screen.getByRole('status');
    expect(status).toHaveTextContent('');

    await userEvent.click(screen.getByRole('button', { name: 'Mark all read' }));

    await waitFor(() => {
      expect(status).toHaveTextContent("Couldn't mark notifications read.");
    });
    expect(screen.getByTestId('notification-badge')).toHaveTextContent('1');
  });

  it('clicking a notification marks it read, clears the badge, and navigates to the topic', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification()],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Ada replied to "Watering Tips"'));

    expect(notificationService.markNotificationsRead).toHaveBeenCalledWith([1]);
    expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/10-watering-tips');
    await waitFor(() => {
      expect(screen.queryByTestId('notification-badge')).not.toBeInTheDocument();
    });
  });

  it('navigates to the specific post anchor when the notification has a post_id', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification({ post_id: 77 })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Ada replied to "Watering Tips"'));

    expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/10-watering-tips#post-77');
  });

  it('does not mark an already-read notification read again on click', async () => {
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [makeNotification({ read_at: '2026-07-14T01:00:00Z' })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Ada replied to "Watering Tips"'));

    expect(notificationService.markNotificationsRead).not.toHaveBeenCalled();
    expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/10-watering-tips');
  });

  it('labels a "quote" notification and deep-links to the QUOTING post, like a reply (todo 342)', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      // post_id is the post that quoted you; quoted_post_id is your own post.
      results: [makeNotification({ verb: 'quote', post_id: 77, quoted_post_id: 41 })],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    const row = await screen.findByText('Ada quoted your post in "Watering Tips"');
    expect(screen.queryByText('Ada replied to "Watering Tips"')).not.toBeInTheDocument();

    await userEvent.click(row);

    expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/10-watering-tips#post-77');
  });

  // A moderator's decision on your held post (owner decision 2026-12-15):
  // no actor is named, the approved row opens its topic, a rejected one
  // opens nothing. A live topic's title always wins over subject_title (a
  // rename or an erasure must reach the row); only a rejected new topic, whose
  // topic is gone, reads subject_title.
  it('labels an approved post and opens the post', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [
        makeNotification({
          verb: 'post_approved',
          actor: null,
          post_id: 77,
          // Never shown while the topic exists.
          subject_title: 'Stale name',
        }),
      ],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Your post in "Watering Tips" was approved'));

    expect(screen.queryByText(/\[deleted\]/)).not.toBeInTheDocument();
    expect(screen.queryByText(/Stale name/)).not.toBeInTheDocument();
    expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/10-watering-tips#post-77');
  });

  it('labels a rejected reply by its live topic and opens nothing', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [
        makeNotification({
          verb: 'post_rejected',
          actor: null,
          post_id: null,
          subject_title: 'Stale name',
        }),
      ],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Your post in "Watering Tips" was not approved'));

    expect(notificationService.markNotificationsRead).toHaveBeenCalledWith([1]);
    expect(mockNavigate).not.toHaveBeenCalled();
  });

  it('labels a rejected new topic by its captured title and opens nothing', async () => {
    vi.mocked(notificationService.fetchUnreadCount).mockResolvedValue(1);
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [
        makeNotification({
          verb: 'post_rejected',
          actor: null,
          topic: null,
          post_id: null,
          subject_title: 'Held topic',
        }),
      ],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));
    await userEvent.click(await screen.findByText('Your post in "Held topic" was not approved'));

    expect(notificationService.markNotificationsRead).toHaveBeenCalledWith([1]);
    expect(mockNavigate).not.toHaveBeenCalled();
    await waitFor(() => {
      expect(screen.queryByTestId('notification-badge')).not.toBeInTheDocument();
    });
  });

  it('labels a decision with no title without naming a topic', async () => {
    vi.mocked(notificationService.fetchNotifications).mockResolvedValue({
      results: [
        makeNotification({ verb: 'post_rejected', actor: null, topic: null, subject_title: '' }),
      ],
      next: null,
      previous: null,
    });
    renderBell();

    await userEvent.click(await screen.findByLabelText(/notifications/i));

    expect(await screen.findByText('Your post was not approved')).toBeInTheDocument();
  });
});
