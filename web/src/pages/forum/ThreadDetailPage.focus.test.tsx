import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import * as ReactRouter from 'react-router-dom';
import ThreadDetailPage from './ThreadDetailPage';
import { createMockThread, createMockPost } from '../../tests/forumUtils';
import * as forumService from '../../services/forumService';
import * as blogService from '../../services/blogService';
import { useAuth } from '../../contexts/AuthContext';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { logger } from '../../utils/logger';
import type { JSONContent } from '@tiptap/react';

vi.mock('react-router-dom', async () => {
  const actual = await vi.importActual('react-router-dom');
  return { ...actual, useParams: vi.fn() };
});
// The real ForumApiError, so the page's status branching runs for real.
vi.mock('../../services/forumService', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../services/forumService')>();
  const mocked = Object.fromEntries(
    Object.entries(actual).map(([k, v]) => [k, typeof v === 'function' ? vi.fn() : v])
  );
  return { ...mocked, ForumApiError: actual.ForumApiError };
});
vi.mock('../../services/blogService');
vi.mock('../../contexts/AuthContext', () => ({ useAuth: vi.fn() }));
// A textarea stand-in that honours autoFocus, which is what this file tests.
vi.mock('../../components/forum/TipTapEditor', async () => {
  const { toComposerDoc } = await import('../../utils/forumBody');
  return {
    default: ({
      onChange,
      placeholder,
      autoFocus,
    }: {
      onChange?: (doc: JSONContent) => void;
      placeholder?: string;
      autoFocus?: boolean;
    }) => (
      <textarea
        aria-label={placeholder || 'body'}
        autoFocus={autoFocus}
        onChange={(e) => onChange?.(toComposerDoc(`<p>${e.target.value}</p>`))}
      />
    ),
  };
});

function renderPage() {
  return render(
    <MemoryRouter initialEntries={['/forum/3-plant-care/12-watering-tips']}>
      <AnnouncerProvider>
        <ThreadDetailPage />
      </AnnouncerProvider>
    </MemoryRouter>
  );
}

beforeEach(() => {
  sessionStorage.clear();
  vi.mocked(ReactRouter.useParams).mockReturnValue({
    categorySlug: '3-plant-care',
    threadSlug: '12-watering-tips',
  });
  vi.mocked(useAuth).mockReturnValue({
    user: { id: 1 },
    isAuthenticated: true,
    revalidateIdentity: vi.fn().mockResolvedValue({ id: 1 }),
  } as unknown as ReturnType<typeof useAuth>);
  vi.mocked(forumService.fetchThreads).mockResolvedValue({
    items: [],
    meta: { next: null, count: 0 },
  });
  vi.mocked(blogService.fetchPopularPosts).mockResolvedValue([]);
});

// Edit, Save and Cancel each unmount the control pressed; focus must move on,
// not drop to <body> (audit F56, WCAG 2.4.3).
describe('ThreadDetailPage edit focus (audit F56)', () => {
  beforeEach(() => {
    vi.mocked(forumService.fetchThread).mockResolvedValue(createMockThread());
    vi.mocked(forumService.fetchPosts).mockResolvedValue({
      items: [
        createMockPost({
          id: '5',
          can_edit: true,
          body: [{ id: 'b', type: 'paragraph', value: '<p>old</p>' }],
        }),
      ],
      meta: { count: 0, next: null, previous: null },
    });
  });

  it('Edit focuses the editor, and Cancel returns focus to the post’s Edit button', async () => {
    renderPage();
    await screen.findByText('old');

    await userEvent.click(screen.getByTitle('Edit post'));
    expect(await screen.findByLabelText('body')).toHaveFocus();

    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    await waitFor(() => expect(screen.getByTitle('Edit post')).toHaveFocus());
  });

  it('a saved edit returns focus to the post’s Edit button', async () => {
    vi.mocked(forumService.updatePost).mockResolvedValue({
      post: createMockPost({
        id: '5',
        can_edit: true,
        body: [{ id: 'b', type: 'paragraph', value: '<p>new body</p>' }],
      }),
      status: 'published',
    });
    renderPage();
    await screen.findByText('old');

    await userEvent.click(screen.getByTitle('Edit post'));
    await userEvent.type(await screen.findByLabelText('body'), 'new body');
    await userEvent.click(screen.getByRole('button', { name: /^Save$/ }));

    await screen.findByText('new body');
    await waitFor(() => expect(screen.getByTitle('Edit post')).toHaveFocus());
  });
});

describe('ThreadDetailPage missing topic (audit F305)', () => {
  it('a 404 shows a not-found page with a heading, not the raw server text and Retry', async () => {
    vi.spyOn(logger, 'error').mockImplementation(() => {});
    vi.mocked(forumService.fetchThread).mockRejectedValue(
      new forumService.ForumApiError('No Topic matches the given query.', 404)
    );
    vi.mocked(forumService.fetchPosts).mockRejectedValue(
      new forumService.ForumApiError('No Topic matches the given query.', 404)
    );
    renderPage();

    expect(await screen.findByRole('heading', { level: 1 })).toBeInTheDocument();
    expect(screen.queryByText(/No Topic matches the given query/)).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Retry' })).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: /forum/i })).toHaveAttribute('href', '/forum');
  });
});
