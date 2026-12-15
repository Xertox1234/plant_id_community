import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import * as ReactRouter from 'react-router-dom';
import ThreadDetailPage from './ThreadDetailPage';
import { createMockThread, createMockPost } from '../../tests/forumUtils';
import * as forumService from '../../services/forumService';
import * as blogService from '../../services/blogService';
import { useAuth } from '../../contexts/AuthContext';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import type { JSONContent } from '@tiptap/react';

// Audit F201: typing in the reply or edit composer must not re-render (and
// re-sanitize) every loaded post. PostCard is memoized; the page must hand it
// handlers whose identity does not change with each keystroke. The real
// PostCard renders here; only its body renderer is swapped for a counter.
const bodyRenders = vi.hoisted(() => ({ count: 0 }));

vi.mock('react-router-dom', async () => {
  const actual = await vi.importActual('react-router-dom');
  return { ...actual, useParams: vi.fn() };
});
vi.mock('../../services/forumService');
vi.mock('../../services/blogService');
vi.mock('../../contexts/AuthContext', () => ({ useAuth: vi.fn() }));
vi.mock('../../components/StreamFieldRenderer', () => ({
  default: () => {
    bodyRenders.count += 1;
    return <div />;
  },
}));
vi.mock('../../components/forum/TipTapEditor', async () => {
  const { toComposerDoc } = await import('../../utils/forumBody');
  return {
    default: ({
      onChange,
      placeholder,
    }: {
      onChange?: (doc: JSONContent) => void;
      placeholder?: string;
    }) => (
      <textarea
        aria-label={placeholder || 'body'}
        onChange={(e) => onChange?.(toComposerDoc(`<p>${e.target.value}</p>`))}
      />
    ),
  };
});

const POSTS = 10;

function renderPage() {
  return render(
    <MemoryRouter initialEntries={['/forum/plant-care/watering-tips']}>
      <AnnouncerProvider>
        <ThreadDetailPage />
      </AnnouncerProvider>
    </MemoryRouter>
  );
}

describe('ThreadDetailPage composer keystrokes (audit F201)', () => {
  beforeEach(() => {
    bodyRenders.count = 0;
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
    vi.mocked(forumService.fetchThread).mockResolvedValue(createMockThread());
    vi.mocked(forumService.fetchPosts).mockResolvedValue({
      items: Array.from({ length: POSTS }, (_, i) =>
        createMockPost({
          id: String(i + 1),
          can_edit: true,
          body: [{ id: `b${i}`, type: 'paragraph', value: `<p>post ${i + 1}</p>` }],
        })
      ),
      meta: { count: POSTS, next: null, previous: null },
    });
  });

  it('typing a reply does not re-render the loaded posts', async () => {
    renderPage();
    // The composer is React.lazy (LazyTipTapEditor). This is the file's first
    // test, so the wait includes a cold import of the editor chain, which runs
    // past findBy's 1 s default when other test files load the workers.
    const composer = await screen.findByLabelText('Write a reply...', {}, { timeout: 5000 });
    await screen.findAllByTitle('Edit post');
    const before = bodyRenders.count;

    await userEvent.type(composer, 'hello');

    expect(bodyRenders.count - before).toBe(0);
  });

  it('typing in an inline edit does not re-render the other posts', async () => {
    renderPage();
    const editButtons = await screen.findAllByTitle('Edit post');
    await userEvent.click(editButtons[0]);
    const editor = await screen.findByLabelText('body');
    const before = bodyRenders.count;

    await userEvent.type(editor, 'hello');

    expect(bodyRenders.count - before).toBe(0);
  });
});
