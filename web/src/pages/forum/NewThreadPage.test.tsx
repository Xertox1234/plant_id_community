import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import * as ReactRouter from 'react-router-dom';
import NewThreadPage from './NewThreadPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { useAuth } from '../../contexts/AuthContext';
import * as forumService from '../../services/forumService';
import { draftKey, saveDraft, loadDraft } from '../../utils/forumDrafts';
import type { JSONContent } from '@tiptap/react';
import { logger } from '../../utils/logger';

vi.mock('react-router-dom', async () => {
  const actual = await vi.importActual<typeof import('react-router-dom')>('react-router-dom');
  return { ...actual, useNavigate: vi.fn(), useSearchParams: vi.fn() };
});

vi.mock('../../services/forumService');

vi.mock('../../contexts/AuthContext', () => ({ useAuth: vi.fn() }));

// Defense-in-depth (todo 297): handleSubmit calls revalidateIdentity() after
// every create (published or pending). Resolving to the SAME identity
// `user` below means no drift is detected, preserving every existing
// test's navigate-on-success assertions.
const mockAuth = () =>
  ({
    user: { id: 1, username: 'test-user' },
    isAuthenticated: true,
    revalidateIdentity: vi.fn().mockResolvedValue({ id: 1, username: 'test-user' }),
  }) as unknown as ReturnType<typeof useAuth>;

// TipTap is heavy + jsdom-hostile — stub it to a textarea. The contract is
// TipTap JSON (todo 526): what is typed is reported as a one-paragraph
// document, and `content` rides through as defaultValue — printed by the
// composer schema, '' when blank — so a restored draft is observable (M3).
vi.mock('../../components/forum/TipTapEditor', async () => {
  const { generateHTML } = await import('@tiptap/react');
  const { FORUM_SCHEMA_EXTENSIONS } = await import('../../components/forum/forumEditorSchema');
  const { isBlankDoc, toComposerDoc } = await import('../../utils/forumBody');
  return {
    default: ({
      content,
      onChange,
    }: {
      content?: JSONContent;
      onChange?: (doc: JSONContent) => void;
    }) => (
      <textarea
        aria-label="body"
        defaultValue={
          content && !isBlankDoc(content) ? generateHTML(content, FORUM_SCHEMA_EXTENSIONS) : ''
        }
        onChange={(e) => onChange?.(toComposerDoc(`<p>${e.target.value}</p>`))}
      />
    ),
  };
});

let mockNavigate: ReturnType<typeof vi.fn>;

function renderPage() {
  return render(
    <MemoryRouter>
      <AnnouncerProvider>
        <NewThreadPage />
      </AnnouncerProvider>
    </MemoryRouter>
  );
}

// Board 5 resolves to a board of its own name, so a test can wait for the
// switch to finish -- the fetch resolved and the page re-rendered with it --
// rather than for the fetch to start (todo 634).
function serveBoardFive() {
  vi.mocked(forumService.fetchForum).mockImplementation(async (id) =>
    Number(id) === 5
      ? { id: '5', name: 'Pests', slug: 'pests', created_at: '' }
      : { id: '3', name: 'Plant Care', slug: 'plant-care', created_at: '' }
  );
}

describe('NewThreadPage', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    sessionStorage.clear();
    mockNavigate = vi.fn();
    vi.mocked(useAuth).mockReturnValue(mockAuth());
    vi.mocked(ReactRouter.useNavigate).mockReturnValue(
      mockNavigate as unknown as ReturnType<typeof ReactRouter.useNavigate>
    );
    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=3-plant-care'),
      vi.fn(),
    ]);
    vi.spyOn(forumService, 'fetchForum').mockResolvedValue({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      created_at: '',
    });
  });

  it('sets a descriptive document title (H9)', async () => {
    renderPage();
    await waitFor(() => expect(document.title).toContain('Start a New Thread'));
  });

  it('published topic → navigates into the new thread', async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));
    await waitFor(() =>
      expect(mockNavigate).toHaveBeenCalledWith('/forum/3-plant-care/12-my-topic')
    );
  });

  // Defense-in-depth (todo 297): the create already succeeded under whatever
  // identity the cookie carried by the time it landed — this can't be
  // prevented, only detected and disclosed instead of silently navigating
  // as if the ORIGINAL user posted it.
  it('shows an identity-drift notice instead of auto-navigating when the acting identity changed mid-submit', async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    vi.mocked(useAuth).mockReturnValue({
      user: { id: 1, username: 'test-user' },
      isAuthenticated: true,
      revalidateIdentity: vi.fn().mockResolvedValue({ id: 2, username: 'someone-else' }),
    } as unknown as ReturnType<typeof useAuth>);

    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

    await screen.findByRole('heading', { name: /session changed/i });
    expect(screen.getByText(/posted as someone-else/i)).toBeInTheDocument();
    expect(mockNavigate).not.toHaveBeenCalled();
    expect(screen.getByRole('link', { name: /view the topic/i })).toHaveAttribute(
      'href',
      '/forum/3-plant-care/12-my-topic'
    );
  });

  // A pending (untrusted-author) topic has no live URL yet — the drift
  // notice must not link into it, and must say it's pending, not published.
  it('shows an identity-drift notice with no live link when the drifted create was pending moderation', async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'pending',
    });
    vi.mocked(useAuth).mockReturnValue({
      user: { id: 1, username: 'test-user' },
      isAuthenticated: true,
      revalidateIdentity: vi.fn().mockResolvedValue({ id: 2, username: 'someone-else' }),
    } as unknown as ReturnType<typeof useAuth>);

    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

    await screen.findByRole('heading', { name: /session changed/i });
    expect(screen.getByText(/posted as someone-else/i)).toBeInTheDocument();
    expect(screen.getByText(/awaiting moderation/i)).toBeInTheDocument();
    expect(mockNavigate).not.toHaveBeenCalled();
    expect(screen.getByRole('link', { name: /back to plant care/i })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /view the topic/i })).not.toBeInTheDocument();
  });

  it('announces a failed submit through the persistent live region (audit M4)', async () => {
    vi.spyOn(forumService, 'createThread').mockRejectedValue(new Error('Failed to create thread'));
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

    // Both the banner and the announcer region carry the text.
    await screen.findAllByText('Failed to create thread');
    // The banner is conditionally mounted (never announced on its own); the
    // assertive announcer region carries the failure.
    await waitFor(() =>
      expect(document.querySelector('[data-announcer="assertive"]')).toHaveTextContent(
        'Failed to create thread'
      )
    );
  });

  it('a passive account swap empties the form and its stored draft (code review, L4)', async () => {
    const { rerender } = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Account A title');
    await userEvent.type(screen.getByLabelText('body'), 'account A body');
    await waitFor(() =>
      expect(sessionStorage.getItem('forum-draft:new-thread:3-plant-care')).toContain(
        'Account A title'
      )
    );

    // A focus revalidation found another account's cookie: same page
    // instance, new identity.
    vi.mocked(useAuth).mockReturnValue({
      ...mockAuth(),
      user: { id: 2, username: 'someone-else' },
    } as unknown as ReturnType<typeof useAuth>);
    rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );

    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue(''));
    expect(screen.getByLabelText('body')).toHaveValue('');
    expect(sessionStorage.getItem('forum-draft:new-thread:3-plant-care')).toBeNull();
  });

  it('pending topic → on-page moderation confirmation, no native alert, no navigation into it (M24)', async () => {
    const alertSpy = vi.spyOn(window, 'alert').mockImplementation(() => {});
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'pending',
    });
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

    // A styled on-page confirmation replaces the old window.alert; we do NOT
    // navigate into the pending (live=False) topic — it would 404.
    await screen.findByRole('heading', { name: /awaiting moderation/i });
    expect(alertSpy).not.toHaveBeenCalled();
    expect(mockNavigate).not.toHaveBeenCalled();
    expect(screen.getByRole('link', { name: /back to plant care/i })).toBeInTheDocument();
    expect(forumService.createThread).toHaveBeenCalledWith(
      {
        boardSlug: 'plant-care',
        title: 'My Topic',
        body: [{ type: 'paragraph', value: '<p>hello</p>' }],
        tags: [],
      },
      expect.any(String)
    );
  });

  describe('poll composer (audit M8)', () => {
    it('sends no poll key at all when the toggle is off', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      // The ordinary compose payload must be untouched by this feature.
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.not.objectContaining({ poll: expect.anything() }),
        expect.any(String)
      );
    });

    it('sends the question and options when the toggle is on', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
      await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
      await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
      await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
      await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.objectContaining({
          poll: { question: 'Best soil?', options: ['Peat', 'Coir'] },
        }),
        expect.any(String)
      );
    });

    it('sends max_choices only when it is above the single-choice default (todo 349)', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
      await userEvent.type(screen.getByLabelText(/poll question/i), 'Pests seen?');
      await userEvent.type(screen.getByLabelText('Poll option 1'), 'Aphids');
      await userEvent.type(screen.getByLabelText('Poll option 2'), 'Mites');

      // The select only offers 1..filled options, so "3 of 2" cannot be
      // chosen; and blanking an option AFTER choosing 3 clamps the value
      // down with the list (review: a controlled value matching no option
      // would gate Post invisibly), so the payload carries the clamped 2.
      const choices = screen.getByLabelText(/choices per voter/i);
      expect(screen.queryByRole('option', { name: '3' })).not.toBeInTheDocument();
      await userEvent.click(screen.getByRole('button', { name: /add option/i }));
      await userEvent.type(screen.getByLabelText('Poll option 3'), 'Scale');
      await userEvent.selectOptions(choices, '3');
      expect(choices).toHaveValue('3');
      await userEvent.clear(screen.getByLabelText('Poll option 3'));
      expect(choices).toHaveValue('2');
      await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.objectContaining({
          poll: { question: 'Pests seen?', options: ['Aphids', 'Mites', ''], max_choices: 2 },
        }),
        expect.any(String)
      );
    });

    it('disables Post when the poll toggle is on but the poll is left blank, so an otherwise-valid topic cannot 400 on an empty poll', async () => {
      vi.spyOn(forumService, 'createThread');
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));

      // Title + body are valid and the poll is untouched (its default two
      // blank option rows) — without folding poll validity into canSubmit,
      // this was clickable and took the WHOLE topic down with a 400.
      expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeDisabled();
      await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
      await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
      // Question filled but still fewer than two non-blank options — still
      // an invalid poll, still disabled.
      expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeDisabled();

      await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
      expect(screen.getByRole('button', { name: /post|create|submit/i })).not.toBeDisabled();
      expect(forumService.createThread).not.toHaveBeenCalled();
    });

    it('adds an option row on demand, up to the server maximum', async () => {
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));

      // Starts at the minimum viable poll: two rows.
      expect(screen.getAllByPlaceholderText(/^Option \d+$/)).toHaveLength(2);
      await userEvent.click(screen.getByRole('button', { name: /add option/i }));
      expect(screen.getAllByPlaceholderText(/^Option \d+$/)).toHaveLength(3);

      // Click up to the cap; the affordance then disappears rather than
      // offering a row the server would reject.
      for (let i = 3; i < 10; i += 1) {
        await userEvent.click(screen.getByRole('button', { name: /add option/i }));
      }
      expect(screen.getAllByPlaceholderText(/^Option \d+$/)).toHaveLength(10);
      expect(screen.queryByRole('button', { name: /add option/i })).not.toBeInTheDocument();
    });

    it('hides the poll fields until the toggle is switched on', async () => {
      renderPage();
      await screen.findByText('Plant Care');

      expect(screen.queryByLabelText(/poll question/i)).not.toBeInTheDocument();
    });

    it('converts a filled-in close time from local wall time to an ISO UTC string (todo 320 #7)', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
      await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
      await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
      await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
      const localValue = '2027-06-15T10:30';
      await userEvent.type(screen.getByLabelText(/closes/i), localValue);
      await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.objectContaining({
          poll: expect.objectContaining({
            // Not the raw local-time string: `datetime-local` carries no
            // timezone, so it must go through Date() before the server
            // (which stores/compares in UTC) sees it.
            closes_at: new Date(localValue).toISOString(),
          }),
        }),
        expect.any(String)
      );
    });

    it('omits closes_at entirely when the close-time field is left blank', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderPage();
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
      await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
      await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
      await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
      await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.objectContaining({
          poll: { question: 'Best soil?', options: ['Peat', 'Coir'] },
        }),
        expect.any(String)
      );
    });
  });

  it('offers a board picker when no ?category= is supplied, and lets you pick one (L4)', async () => {
    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([new URLSearchParams(''), vi.fn()]);
    vi.spyOn(forumService, 'fetchForums').mockResolvedValue([
      { id: '3', name: 'Plant Care', slug: 'plant-care', created_at: '' },
      { id: '4', name: 'Pests', slug: 'pests', created_at: '' },
    ]);
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });

    renderPage();

    // Picker appears (no dead-end error); submit is disabled until a board is chosen.
    const picker = await screen.findByLabelText('Board');
    expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeDisabled();

    await userEvent.selectOptions(picker, '3');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

    await waitFor(() =>
      expect(forumService.createThread).toHaveBeenCalledWith(
        {
          boardSlug: 'plant-care',
          title: 'My Topic',
          body: [{ type: 'paragraph', value: '<p>hello</p>' }],
          tags: [],
        },
        expect.any(String)
      )
    );
  });

  it('leaves the board crumb out of the breadcrumb until a board is chosen (F304)', async () => {
    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([new URLSearchParams(''), vi.fn()]);
    vi.spyOn(forumService, 'fetchForums').mockResolvedValue([
      { id: '3', name: 'Plant Care', slug: 'plant-care', created_at: '' },
    ]);

    renderPage();
    await screen.findByLabelText('Board');

    const crumbs = screen.getByRole('navigation', { name: 'Breadcrumb' });
    // Forum, then New Thread: no empty middle link, no doubled separator.
    expect(Array.from(crumbs.querySelectorAll('li')).map((li) => li.textContent?.trim())).toEqual([
      'Forum',
      '/',
      'New Thread',
    ]);
  });

  it('restores a saved composer draft, then clears it once posted (M3)', async () => {
    // Wave 1 (#473) made composer state survive a refresh/back-nav within the
    // tab: the draft is written to sessionStorage on every keystroke and read
    // back on mount. This is the page-level proof — forumDrafts.test.ts covers
    // only the storage helper. The body here is a draft saved BEFORE todo 526
    // (the editor's HTML): it must still restore, as a composer document.
    const key = draftKey('new-thread', '3-plant-care');
    saveDraft(key, JSON.stringify({ title: 'Half-written topic', body: '<p>saved body</p>' }));
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });

    renderPage();
    await screen.findByText('Plant Care');

    expect(screen.getByLabelText(/title/i)).toHaveValue('Half-written topic');
    expect(screen.getByLabelText('body')).toHaveValue('<p>saved body</p>');

    // The restored values are real component state, not just rendered defaults:
    // posting without retyping sends them verbatim.
    await userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));
    await waitFor(() =>
      expect(forumService.createThread).toHaveBeenCalledWith(
        {
          boardSlug: 'plant-care',
          title: 'Half-written topic',
          body: [{ type: 'paragraph', value: '<p>saved body</p>' }],
          tags: [],
        },
        expect.any(String)
      )
    );
    // Posted drafts must not resurrect on the next visit.
    expect(loadDraft(key)).toBeNull();
  });

  it('saves the composer body as a TipTap JSON document and restores it (todo 526)', async () => {
    const key = draftKey('new-thread', '3-plant-care');
    const { unmount } = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'T');
    await userEvent.type(screen.getByLabelText('body'), 'kept');
    await waitFor(() => expect(loadDraft(key)).toContain('kept'));
    expect(JSON.parse(loadDraft(key) ?? '{}').body).toEqual({
      type: 'doc',
      content: [{ type: 'paragraph', content: [{ type: 'text', text: 'kept' }] }],
    });
    unmount();

    renderPage();
    await screen.findByText('Plant Care');
    expect(screen.getByLabelText('body')).toHaveValue('<p>kept</p>');
  });

  it('leaves a draft the schema rejects untouched until the user edits (todo 538)', async () => {
    // A JSON body the composer schema does not accept (what a future schema
    // change would make of today's drafts). It mounts as an empty body;
    // persisting that on mount would silently delete the stored draft.
    // Owner decision 2026-10-10: log, do not salvage, and keep the stored
    // value byte-for-byte until the user edits.
    const warn = vi.spyOn(logger, 'warn');
    const key = draftKey('new-thread', '3-plant-care');
    // A paragraph nested in a paragraph: ProseMirror's check() quotes the
    // offending content in its message, author text included.
    const stored = JSON.stringify({
      title: '',
      body: {
        type: 'doc',
        content: [
          {
            type: 'paragraph',
            content: [{ type: 'paragraph', content: [{ type: 'text', text: 'private words' }] }],
          },
        ],
      },
      tags: '',
    });
    saveDraft(key, stored);

    renderPage();
    await screen.findByText('Plant Care');

    expect(screen.getByLabelText('body')).toHaveValue('');
    expect(warn).toHaveBeenCalledWith(
      expect.stringMatching(/schema check/),
      expect.objectContaining({ component: 'forumBody' })
    );
    // The warning names the failure, never the draft's content.
    expect(JSON.stringify(warn.mock.calls)).not.toContain('private words');
    expect(loadDraft(key)).toBe(stored);

    // The first edit is the user's call: from then on the draft follows the form.
    await userEvent.type(screen.getByLabelText(/title/i), 'Fresh start');
    await waitFor(() => expect(loadDraft(key)).toContain('Fresh start'));
  });

  it('removes the draft when an edit is undone back to an empty form (todo 544)', async () => {
    // The untouched guard compared title by value, so typing 'x' and
    // deleting it looked untouched again and left {title: 'x'} stored.
    const key = draftKey('new-thread', '3-plant-care');
    renderPage();
    await screen.findByText('Plant Care');

    await userEvent.type(screen.getByLabelText(/title/i), 'x');
    await waitFor(() => expect(loadDraft(key)).toContain('"title":"x"'));
    await userEvent.clear(screen.getByLabelText(/title/i));

    await waitFor(() => expect(loadDraft(key)).toBeNull());
  });

  it('stores the reverted value when an edit returns a field to its mounted value (todo 544)', async () => {
    // Restored title 'abc'; type 'd' (stored 'abcd'), then backspace. The
    // stored draft must follow the form back to 'abc', not keep 'abcd'.
    const key = draftKey('new-thread', '3-plant-care');
    saveDraft(key, JSON.stringify({ title: 'abc', body: '<p>kept</p>', tags: '' }));
    renderPage();
    await screen.findByText('Plant Care');

    const titleInput = screen.getByLabelText(/title/i);
    await userEvent.type(titleInput, 'd');
    await waitFor(() => expect(loadDraft(key)).toContain('"title":"abcd"'));
    await userEvent.type(titleInput, '{Backspace}');

    await waitFor(() => expect(loadDraft(key)).toContain('"title":"abc"'));
    expect(loadDraft(key)).not.toContain('abcd');
  });

  it('keeps an image-only body as a draft (todo 544)', async () => {
    // isBlankDoc counts an image-only body as blank (not postable), but the
    // persist effect uses isEmptyDoc: the upload is the user's content.
    const key = draftKey('new-thread', '3-plant-care');
    renderPage();
    await screen.findByText('Plant Care');

    fireEvent.change(screen.getByLabelText('body'), {
      target: { value: '<img src="https://cdn/x.jpg" data-image-id="5">' },
    });

    await waitFor(() => expect(loadDraft(key)).not.toBeNull());
    const stored = JSON.parse(loadDraft(key) ?? '{}');
    expect(stored.title).toBe('');
    expect(JSON.stringify(stored.body)).toContain('"imageId":"5"');

    // Still blank for the submit gate (todo 549): with a title, Post stays
    // disabled because isBlankDoc, not isEmptyDoc, gates the body.
    await userEvent.type(screen.getByLabelText(/title/i), 'Pictured');
    await waitFor(() => expect(loadDraft(key)).toContain('"title":"Pictured"'));
    expect(screen.getByRole('button', { name: /post thread/i })).toBeDisabled();
  });

  it('stores the reverted tags when an edit returns them to their mounted value (todo 549)', async () => {
    const key = draftKey('new-thread', '3-plant-care');
    saveDraft(key, JSON.stringify({ title: 'T', body: '<p>kept</p>', tags: 'fern' }));
    renderPage();
    await screen.findByText('Plant Care');

    const tagsInput = screen.getByLabelText(/tags/i);
    await userEvent.type(tagsInput, 's');
    await waitFor(() => expect(JSON.parse(loadDraft(key) ?? '{}').tags).toBe('ferns'));
    await userEvent.type(tagsInput, '{Backspace}');

    await waitFor(() => expect(JSON.parse(loadDraft(key) ?? '{}').tags).toBe('fern'));
  });

  it('stores the reverted body when an edit returns it to its mounted text (todo 549)', async () => {
    const key = draftKey('new-thread', '3-plant-care');
    saveDraft(key, JSON.stringify({ title: 'T', body: '<p>kept</p>', tags: '' }));
    renderPage();
    await screen.findByText('Plant Care');

    const bodyInput = screen.getByLabelText('body');
    const storedText = () => JSON.stringify(JSON.parse(loadDraft(key) ?? '{}').body);
    fireEvent.change(bodyInput, { target: { value: 'kept more' } });
    await waitFor(() => expect(storedText()).toContain('kept more'));
    fireEvent.change(bodyInput, { target: { value: 'kept' } });

    await waitFor(() =>
      expect(JSON.parse(loadDraft(key) ?? '{}').body).toEqual({
        type: 'doc',
        content: [{ type: 'paragraph', content: [{ type: 'text', text: 'kept' }] }],
      })
    );
  });

  it("leaves another board's draft alone when ?category= changes without a remount (todo 549)", async () => {
    // The route has no key: the AppShell/palette "Start a thread" link
    // changes ?category= under a mounted page. A touched form emptied
    // before the switch must not delete the new board's stored draft, and a
    // touched form with text must not overwrite it.
    const keyA = draftKey('new-thread', '3-plant-care');
    const keyB = draftKey('new-thread', '5-pests');
    const storedB = JSON.stringify({ title: 'Board B words', body: '<p>b</p>', tags: '' });
    saveDraft(keyB, storedB);
    const view = renderPage();
    await screen.findByText('Plant Care');

    await userEvent.type(screen.getByLabelText(/title/i), 'x');
    await waitFor(() => expect(loadDraft(keyA)).toContain('"title":"x"'));
    await userEvent.clear(screen.getByLabelText(/title/i));
    await waitFor(() => expect(loadDraft(keyA)).toBeNull());

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(forumService.fetchForum).toHaveBeenCalledWith(5));
    // Board B's draft is loaded into the form (todo 575), not left unseen
    // under a form the next keystroke would save over it.
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Board B words'));
    expect(screen.getByLabelText('body')).toHaveValue('<p>b</p>');
    expect(loadDraft(keyB)).toBe(storedB);
    expect(loadDraft(keyA)).toBeNull();

    // The guard re-arms per key: the user's next edit extends B's draft.
    await userEvent.type(screen.getByLabelText(/title/i), 'y');
    await waitFor(() => expect(loadDraft(keyB)).toContain('"title":"Board B wordsy"'));
    expect(loadDraft(keyA)).toBeNull();
  });

  it("loads the new board's draft and keeps the old board's text under its own key on a ?category= change (todo 575)", async () => {
    const keyA = draftKey('new-thread', '3-plant-care');
    const keyB = draftKey('new-thread', '5-pests');
    const storedB = JSON.stringify({ title: 'Pest question', body: '<p>aphids</p>', tags: 'bugs' });
    saveDraft(keyB, storedB);
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await waitFor(() => expect(loadDraft(keyA)).toContain('"title":"Board A"'));
    const storedA = loadDraft(keyA);

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(forumService.fetchForum).toHaveBeenCalledWith(5));
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Pest question'));
    expect(screen.getByLabelText('body')).toHaveValue('<p>aphids</p>');
    expect(screen.getByLabelText(/tags/i)).toHaveValue('bugs');
    // Loading writes nothing: both stored drafts are exactly as they were.
    expect(loadDraft(keyB)).toBe(storedB);
    expect(loadDraft(keyA)).toBe(storedA);

    await userEvent.type(screen.getByLabelText(/title/i), '!');
    await waitFor(() => expect(loadDraft(keyB)).toContain('"title":"Pest question!"'));
    expect(JSON.parse(loadDraft(keyB) ?? '{}').tags).toBe('bugs');
    expect(loadDraft(keyA)).toBe(storedA);
  });

  it("keeps a new board's unreadable draft untouched until the user edits, on a ?category= change (todo 575)", async () => {
    const keyA = draftKey('new-thread', '3-plant-care');
    const keyB = draftKey('new-thread', '5-pests');
    const storedB = '{not json';
    saveDraft(keyB, storedB);
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await waitFor(() => expect(loadDraft(keyA)).toContain('Board A'));
    const storedA = loadDraft(keyA);

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(forumService.fetchForum).toHaveBeenCalledWith(5));
    // B has a stored draft, so the form switches to it — empty, as on mount.
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue(''));
    expect(loadDraft(keyB)).toBe(storedB);
    // Board A's draft survives the switch byte-for-byte (todo 597).
    expect(loadDraft(keyA)).toBe(storedA);

    await userEvent.type(screen.getByLabelText(/title/i), 'New');
    await waitFor(() => expect(loadDraft(keyB)).toContain('"title":"New"'));
    expect(loadDraft(keyA)).toBe(storedA);
  });

  it("restores board A's draft on a switch back from board B (todo 597)", async () => {
    const keyA = draftKey('new-thread', '3-plant-care');
    const keyB = draftKey('new-thread', '5-pests');
    saveDraft(
      keyB,
      JSON.stringify({ title: 'Pest question', body: '<p>aphids</p>', tags: 'bugs' })
    );
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await userEvent.type(screen.getByLabelText(/tags/i), 'soil');
    await waitFor(() => expect(JSON.parse(loadDraft(keyA) ?? '{}').tags).toBe('soil'));
    const storedA = loadDraft(keyA);

    const switchTo = (category: string) => {
      vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
        new URLSearchParams(`category=${category}`),
        vi.fn(),
      ]);
      view.rerender(
        <MemoryRouter>
          <AnnouncerProvider>
            <NewThreadPage />
          </AnnouncerProvider>
        </MemoryRouter>
      );
    };

    switchTo('5-pests');
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Pest question'));

    switchTo('3-plant-care');
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Board A'));
    expect(screen.getByLabelText(/tags/i)).toHaveValue('soil');
    expect(loadDraft(keyA)).toBe(storedA);

    // Back on A, the next edit extends A's draft, not B's.
    await userEvent.type(screen.getByLabelText(/title/i), '!');
    await waitFor(() => expect(loadDraft(keyA)).toContain('"title":"Board A!"'));
    expect(JSON.parse(loadDraft(keyB) ?? '{}').title).toBe('Pest question');
  });

  it("resets the poll fields when a ?category= change loads the new board's draft (todo 597)", async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    saveDraft(
      draftKey('new-thread', '5-pests'),
      JSON.stringify({ title: 'Pest question', body: '<p>aphids</p>', tags: '' })
    );
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
    await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
    await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
    await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Pest question'));
    expect(screen.getByRole('checkbox', { name: /add a poll/i })).not.toBeChecked();
    expect(screen.queryByLabelText(/poll question/i)).not.toBeInTheDocument();

    // Re-enabled, the poll starts blank: board A's question and options are gone.
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
    expect(screen.getByLabelText(/poll question/i)).toHaveValue('');
    expect(screen.getByLabelText('Poll option 1')).toHaveValue('');
    expect(screen.getByLabelText('Poll option 2')).toHaveValue('');
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));

    await userEvent.click(screen.getByRole('button', { name: /post thread/i }));
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
    expect(forumService.createThread).toHaveBeenCalledWith(
      expect.not.objectContaining({ poll: expect.anything() }),
      expect.any(String)
    );
  });

  it("resets the poll close time and choices per voter when a ?category= change loads the new board's draft (todo 615)", async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    saveDraft(
      draftKey('new-thread', '5-pests'),
      JSON.stringify({ title: 'Pest question', body: '<p>aphids</p>', tags: '' })
    );
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
    await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
    await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
    await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
    await userEvent.selectOptions(screen.getByLabelText(/choices per voter/i), '2');
    fireEvent.change(screen.getByLabelText(/closes/i), { target: { value: '2099-01-01T10:00' } });
    expect(screen.getByLabelText(/choices per voter/i)).toHaveValue('2');
    expect(screen.getByLabelText(/closes/i)).toHaveValue('2099-01-01T10:00');

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Pest question'));

    // Re-enabled and filled again with two options, the poll posts with the
    // defaults: a kept max-choices of 2 would still apply to two filled
    // options, and a kept close time would be sent.
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
    expect(screen.getByLabelText(/closes/i)).toHaveValue('');
    await userEvent.type(screen.getByLabelText(/poll question/i), 'Pest seen?');
    await userEvent.type(screen.getByLabelText('Poll option 1'), 'Aphids');
    await userEvent.type(screen.getByLabelText('Poll option 2'), 'Mites');
    expect(screen.getByLabelText(/choices per voter/i)).toHaveValue('1');

    await userEvent.click(screen.getByRole('button', { name: /post thread/i }));
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
    expect(vi.mocked(forumService.createThread).mock.calls[0][0].poll).toEqual({
      question: 'Pest seen?',
      options: ['Aphids', 'Mites'],
    });
  });

  it('keeps the poll when a ?category= change goes to a board with no stored draft (todo 615)', async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    serveBoardFive();
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await userEvent.click(screen.getByRole('checkbox', { name: /add a poll/i }));
    await userEvent.type(screen.getByLabelText(/poll question/i), 'Best soil?');
    await userEvent.type(screen.getByLabelText('Poll option 1'), 'Peat');
    await userEvent.type(screen.getByLabelText('Poll option 2'), 'Coir');
    await userEvent.selectOptions(screen.getByLabelText(/choices per voter/i), '2');

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    // Wait for the switch to finish, not just start: a reset that landed in a
    // later tick (after the fetch resolves) would pass a wait on the call.
    await screen.findByText('Pests');
    // No draft to load: the text stays (owner decision 2026-10-11), and the
    // poll stays with it.
    expect(screen.getByLabelText(/title/i)).toHaveValue('Board A');
    expect(screen.getByRole('checkbox', { name: /add a poll/i })).toBeChecked();
    expect(screen.getByLabelText(/poll question/i)).toHaveValue('Best soil?');
    expect(screen.getByLabelText('Poll option 1')).toHaveValue('Peat');
    expect(screen.getByLabelText('Poll option 2')).toHaveValue('Coir');
    expect(screen.getByLabelText(/choices per voter/i)).toHaveValue('2');

    await userEvent.click(screen.getByRole('button', { name: /post thread/i }));
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
    expect(vi.mocked(forumService.createThread).mock.calls[0][0].poll).toEqual({
      question: 'Best soil?',
      options: ['Peat', 'Coir'],
      max_choices: 2,
    });
  });

  it('drops a half-filled poll, and says so, on a switch to a board without can_poll (F17)', async () => {
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    serveBoardFive();
    vi.mocked(forumService.fetchForumRow).mockImplementation(async (id) => ({
      id: String(id),
      name: Number(id) === 5 ? 'Pests' : 'Plant Care',
      slug: Number(id) === 5 ? 'pests' : 'plant-care',
      created_at: '',
      capabilities: {
        can_post: true,
        can_reply: true,
        can_poll: Number(id) !== 5,
        can_attach: true,
      },
    }));
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    // Enabled but left incomplete: no question, no options.
    await userEvent.click(await screen.findByRole('checkbox', { name: /add a poll/i }));

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await screen.findByText('Pests');
    await waitFor(() =>
      expect(screen.queryByRole('checkbox', { name: /add a poll/i })).not.toBeInTheDocument()
    );
    expect(screen.getByText(/polls are not available in this forum/i)).toBeInTheDocument();

    const post = screen.getByRole('button', { name: /post thread/i });
    expect(post).toBeEnabled();
    await userEvent.click(post);
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
    expect(vi.mocked(forumService.createThread).mock.calls[0][0]).not.toHaveProperty('poll');
  });

  it.each([
    ['null', 'null', ''],
    ['a number', '5', ''],
    ['an array', '[]', ''],
    ['a non-string title and tags', '{"title":1,"tags":[],"body":"<p>kept</p>"}', '<p>kept</p>'],
  ])(
    'reads a stored draft that is %s as blank fields, without crashing (todo 597)',
    async (_label, raw, body) => {
      const key = draftKey('new-thread', '3-plant-care');
      saveDraft(key, raw);
      renderPage();
      await screen.findByText('Plant Care');

      expect(screen.getByLabelText(/title/i)).toHaveValue('');
      expect(screen.getByLabelText(/tags/i)).toHaveValue('');
      // The body is read on its own: a bad title or tags does not blank it.
      expect(screen.getByLabelText('body')).toHaveValue(body);
      // Untouched, the stored value stays exactly as it was (todo 538).
      expect(loadDraft(key)).toBe(raw);
      await userEvent.type(screen.getByLabelText(/title/i), 'Fixed');
      await waitFor(() => expect(loadDraft(key)).toContain('"title":"Fixed"'));
    }
  );

  it("reads a non-string title or tags in the new board's draft as blank on a ?category= change (todo 597)", async () => {
    const keyB = draftKey('new-thread', '5-pests');
    const storedB = '{"title":5,"tags":["x"],"body":"<p>b</p>"}';
    saveDraft(keyB, storedB);
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(screen.getByLabelText('body')).toHaveValue('<p>b</p>'));
    expect(screen.getByLabelText(/title/i)).toHaveValue('');
    expect(screen.getByLabelText(/tags/i)).toHaveValue('');
    expect(loadDraft(keyB)).toBe(storedB);
  });

  it('does not copy a touched form into the new board key on a ?category= change (todo 549)', async () => {
    const keyA = draftKey('new-thread', '3-plant-care');
    const keyB = draftKey('new-thread', '5-pests');
    const view = renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'Board A');
    await waitFor(() =>
      expect(loadDraft(draftKey('new-thread', '3-plant-care'))).toContain('Board A')
    );

    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=5-pests'),
      vi.fn(),
    ]);
    view.rerender(
      <MemoryRouter>
        <AnnouncerProvider>
          <NewThreadPage />
        </AnnouncerProvider>
      </MemoryRouter>
    );
    await waitFor(() => expect(forumService.fetchForum).toHaveBeenCalledWith(5));
    expect(loadDraft(keyB)).toBeNull();
    // Board B has no stored draft, so the form keeps board A's text (owner
    // decision 2026-10-11) and A's draft stays saved under A's key.
    expect(screen.getByLabelText(/title/i)).toHaveValue('Board A');

    // The next edit is the user's: it is saved under B's key — the whole
    // form, not just the keystroke — and A's stored draft is not touched.
    await userEvent.type(screen.getByLabelText(/title/i), 'x');
    await waitFor(() => expect(loadDraft(keyB)).toContain('"title":"Board Ax"'));
    expect(loadDraft(keyA)).toContain('"title":"Board A"');
    expect(loadDraft(keyA)).not.toContain('Board Ax');
  });

  describe('"Ask the community" handoff (audit M6)', () => {
    const HANDOFF = {
      identification: {
        image_id: 42,
        provider: 'plant_id',
        candidates: [
          { name: 'Swiss cheese plant', scientific_name: 'Monstera deliciosa', confidence: 0.82 },
        ],
      },
      identificationPreviewUrl: 'http://localhost:8000/media/images/plant.jpg',
    };

    function renderWithHandoff(state: unknown) {
      return render(
        <MemoryRouter initialEntries={[{ pathname: '/forum/new-thread', state }]}>
          <AnnouncerProvider>
            <NewThreadPage />
          </AnnouncerProvider>
        </MemoryRouter>
      );
    }

    it('shows the attachment and sends it with the create', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderWithHandoff(HANDOFF);
      await screen.findByText('Plant Care');

      // Visible before the user posts — it carries their photo, so attaching
      // it silently would be the wrong default.
      expect(screen.getByText(/identification attached/i)).toBeInTheDocument();
      expect(screen.getByText(/Swiss cheese plant \(82%\)/)).toBeInTheDocument();
      expect(screen.getByRole('img')).toHaveAttribute('src', HANDOFF.identificationPreviewUrl);

      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('button', { name: /post thread/i }));

      await waitFor(() =>
        expect(forumService.createThread).toHaveBeenCalledWith(
          {
            boardSlug: 'plant-care',
            title: 'Is this Swiss cheese plant?',
            body: [{ type: 'paragraph', value: '<p>hello</p>' }],
            tags: [],
            identification: HANDOFF.identification,
          },
          expect.any(String)
        )
      );
    });

    it('completes the real flagship flow: no ?category=, pick a board, post', async () => {
      // The entry point navigates to a BARE /forum/new-thread — no
      // ?category= — so the live path is the board-picker one (L4), not the
      // pre-selected board every other test here mocks.
      vi.mocked(ReactRouter.useSearchParams).mockReturnValue([new URLSearchParams(''), vi.fn()]);
      vi.spyOn(forumService, 'fetchForums').mockResolvedValue([
        { id: '3', name: 'Plant Care', slug: 'plant-care', created_at: '' },
      ]);
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderWithHandoff(HANDOFF);

      const picker = await screen.findByLabelText('Board');
      expect(screen.getByText(/identification attached/i)).toBeInTheDocument();

      await userEvent.selectOptions(picker, '3');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('button', { name: /post thread/i }));

      await waitFor(() =>
        expect(forumService.createThread).toHaveBeenCalledWith(
          {
            boardSlug: 'plant-care',
            title: 'Is this Swiss cheese plant?',
            body: [{ type: 'paragraph', value: '<p>hello</p>' }],
            tags: [],
            identification: HANDOFF.identification,
          },
          expect.any(String)
        )
      );
    });

    it('suggests a title, which a saved draft still overrides', async () => {
      saveDraft(
        draftKey('new-thread', '3-plant-care'),
        JSON.stringify({ title: 'My own wording' })
      );
      renderWithHandoff(HANDOFF);
      await screen.findByText('Plant Care');

      expect(screen.getByLabelText(/title/i)).toHaveValue('My own wording');
    });

    it('lets the user drop the attachment before posting', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      renderWithHandoff(HANDOFF);
      await screen.findByText('Plant Care');

      await userEvent.click(screen.getByRole('button', { name: /remove/i }));
      expect(screen.queryByText(/identification attached/i)).not.toBeInTheDocument();

      await userEvent.type(screen.getByLabelText('body'), 'hello');
      await userEvent.click(screen.getByRole('button', { name: /post thread/i }));

      await waitFor(() =>
        expect(forumService.createThread).toHaveBeenCalledWith(
          expect.not.objectContaining({ identification: expect.anything() }),
          expect.any(String)
        )
      );
    });

    it("drops the attachment when a ?category= change loads the new board's draft (todo 597)", async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      saveDraft(
        draftKey('new-thread', '5-pests'),
        JSON.stringify({ title: 'Pest question', body: '<p>aphids</p>', tags: '' })
      );
      const view = renderWithHandoff(HANDOFF);
      await screen.findByText('Plant Care');
      expect(screen.getByText(/identification attached/i)).toBeInTheDocument();

      vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
        new URLSearchParams('category=5-pests'),
        vi.fn(),
      ]);
      // Same router state: MemoryRouter reads initialEntries at mount only.
      view.rerender(
        <MemoryRouter initialEntries={[{ pathname: '/forum/new-thread', state: HANDOFF }]}>
          <AnnouncerProvider>
            <NewThreadPage />
          </AnnouncerProvider>
        </MemoryRouter>
      );
      await waitFor(() => expect(screen.getByLabelText(/title/i)).toHaveValue('Pest question'));
      expect(screen.queryByText(/identification attached/i)).not.toBeInTheDocument();
      expect(screen.queryByRole('img')).not.toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: /post thread/i }));
      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.not.objectContaining({ identification: expect.anything() }),
        expect.any(String)
      );
    });

    it('keeps the attachment when a ?category= change goes to a board with no stored draft (todo 615)', async () => {
      vi.spyOn(forumService, 'createThread').mockResolvedValue({
        id: '12',
        slug: 'my-topic',
        status: 'published',
      });
      serveBoardFive();
      const view = renderWithHandoff(HANDOFF);
      await screen.findByText('Plant Care');
      await userEvent.type(screen.getByLabelText('body'), 'hello');

      vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
        new URLSearchParams('category=5-pests'),
        vi.fn(),
      ]);
      view.rerender(
        <MemoryRouter initialEntries={[{ pathname: '/forum/new-thread', state: HANDOFF }]}>
          <AnnouncerProvider>
            <NewThreadPage />
          </AnnouncerProvider>
        </MemoryRouter>
      );
      // The switch finished, not just started (todo 634).
      await screen.findByText('Pests');
      // No draft to load: the text stays, and the photo that goes with it.
      expect(screen.getByLabelText(/title/i)).toHaveValue('Is this Swiss cheese plant?');
      expect(screen.getByText(/identification attached/i)).toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: /post thread/i }));
      await waitFor(() => expect(forumService.createThread).toHaveBeenCalled());
      expect(forumService.createThread).toHaveBeenCalledWith(
        expect.objectContaining({ identification: HANDOFF.identification }),
        expect.any(String)
      );
    });

    it('degrades to a plain composer when there is no handoff (reload, direct visit)', async () => {
      renderWithHandoff(null);
      await screen.findByText('Plant Care');

      expect(screen.queryByText(/identification attached/i)).not.toBeInTheDocument();
      expect(screen.getByLabelText(/title/i)).toHaveValue('');
    });

    it('ignores a malformed handoff rather than crashing mid-compose', async () => {
      renderWithHandoff({ identification: { candidates: 'not-an-array' } });
      await screen.findByText('Plant Care');

      expect(screen.queryByText(/identification attached/i)).not.toBeInTheDocument();
    });
  });

  it('blocks submit until both title and body are filled', async () => {
    renderPage();
    await screen.findByText('Plant Care');
    expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeDisabled();
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeDisabled();
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    expect(screen.getByRole('button', { name: /post|create|submit/i })).toBeEnabled();
  });
});

describe('NewThreadPage topic template (todo 678)', () => {
  const key = draftKey('new-thread', '3-plant-care');

  beforeEach(() => {
    vi.clearAllMocks();
    sessionStorage.clear();
    vi.mocked(useAuth).mockReturnValue(mockAuth());
    vi.mocked(ReactRouter.useNavigate).mockReturnValue(
      vi.fn() as unknown as ReturnType<typeof ReactRouter.useNavigate>
    );
    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=3-plant-care'),
      vi.fn(),
    ]);
    vi.spyOn(forumService, 'fetchForum').mockResolvedValue({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      created_at: '',
    });
  });

  it('prefills an empty composer, one paragraph per line, without saving a draft', async () => {
    vi.mocked(forumService.fetchForumTopicTemplate).mockResolvedValue(
      'What plant is it?\nWhat changed?'
    );
    renderPage();

    await waitFor(() =>
      expect((screen.getByLabelText('body') as HTMLTextAreaElement).value).toBe(
        '<p>What plant is it?</p><p>What changed?</p>'
      )
    );
    expect(forumService.fetchForumTopicTemplate).toHaveBeenCalledWith('3');
    expect(loadDraft(key)).toBeNull();
  });

  it('never overwrites a saved draft', async () => {
    saveDraft(key, JSON.stringify({ title: 'Mine', body: '<p>my own words</p>' }));
    vi.mocked(forumService.fetchForumTopicTemplate).mockResolvedValue('Template line');
    renderPage();

    await waitFor(() => expect(forumService.fetchForumTopicTemplate).toHaveBeenCalled());
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect((screen.getByLabelText('body') as HTMLTextAreaElement).value).toBe(
      '<p>my own words</p>'
    );
    expect(JSON.parse(loadDraft(key) as string).body).toBe('<p>my own words</p>');
  });

  it('keeps text typed before the template arrives', async () => {
    let resolveTemplate: (value: string) => void = () => {};
    vi.mocked(forumService.fetchForumTopicTemplate).mockReturnValue(
      new Promise<string>((resolve) => {
        resolveTemplate = resolve;
      })
    );
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText('body'), 'typed first');

    resolveTemplate('Template line');
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect((screen.getByLabelText('body') as HTMLTextAreaElement).value).toBe('typed first');
  });

  describe('forum capabilities (todos 669, 677)', () => {
    const row = (capabilities: Partial<Record<string, boolean>>, extra = {}) => ({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      created_at: '',
      capabilities: {
        can_post: true,
        can_reply: true,
        can_poll: true,
        can_attach: true,
        ...capabilities,
      },
      ...extra,
    });

    it('offers the poll when the member may add one', async () => {
      vi.mocked(forumService.fetchForumRow).mockResolvedValue(row({}));
      renderPage();
      await screen.findByText('Plant Care');
      await waitFor(() => expect(forumService.fetchForumRow).toHaveBeenCalledWith('3'));
      expect(screen.getByLabelText(/Add a poll/)).toBeInTheDocument();
    });

    it('hides the poll where the member lacks the poll flag', async () => {
      vi.mocked(forumService.fetchForumRow).mockResolvedValue(row({ can_poll: false }));
      renderPage();
      await screen.findByText('Plant Care');
      await waitFor(() => expect(screen.queryByLabelText(/Add a poll/)).not.toBeInTheDocument());
    });

    it('disables posting where the member may not start topics', async () => {
      vi.mocked(forumService.fetchForumRow).mockResolvedValue(row({ can_post: false }));
      renderPage();
      expect(await screen.findByRole('alert')).toHaveTextContent(
        'You cannot start topics in this forum.'
      );
      await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
      await userEvent.type(screen.getByLabelText('body'), 'hello');
      expect(screen.getByRole('button', { name: /post thread/i })).toBeDisabled();
    });

    it('says a closed forum is closed', async () => {
      vi.mocked(forumService.fetchForumRow).mockResolvedValue(
        row(
          { can_post: false, can_reply: false, can_poll: false, can_attach: false },
          { is_closed: true }
        )
      );
      renderPage();
      expect(await screen.findByRole('alert')).toHaveTextContent(
        'This forum is closed to new topics.'
      );
    });
  });
});

// Audit F144: the topic's Idempotency-Key belongs to the compose action, so a
// retry after a lost response replays the first create instead of a duplicate.
describe('NewThreadPage Idempotency-Key (F144)', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    sessionStorage.clear();
    mockNavigate = vi.fn();
    vi.mocked(useAuth).mockReturnValue(mockAuth());
    vi.mocked(ReactRouter.useNavigate).mockReturnValue(
      mockNavigate as unknown as ReturnType<typeof ReactRouter.useNavigate>
    );
    vi.mocked(ReactRouter.useSearchParams).mockReturnValue([
      new URLSearchParams('category=3-plant-care'),
      vi.fn(),
    ]);
    vi.spyOn(forumService, 'fetchForum').mockResolvedValue({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      created_at: '',
    });
  });

  const keyOf = (n: number) => vi.mocked(forumService.createThread).mock.calls[n][1];
  const submit = () => userEvent.click(screen.getByRole('button', { name: /post|create|submit/i }));

  it('reuses the key when the same topic is submitted again after a failure', async () => {
    vi.spyOn(forumService, 'createThread')
      .mockRejectedValueOnce(new Error('Failed to fetch'))
      .mockResolvedValueOnce({ id: '12', slug: 'my-topic', status: 'published' });
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await submit();
    await screen.findAllByText('Failed to fetch');
    await submit();
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalledTimes(2));

    expect(typeof keyOf(0)).toBe('string');
    expect(keyOf(1)).toBe(keyOf(0));
  });

  it('keeps the key when the identity check after a created topic fails', async () => {
    vi.mocked(useAuth).mockReturnValue({
      ...mockAuth(),
      revalidateIdentity: vi
        .fn()
        .mockRejectedValueOnce(new Error('Network down'))
        .mockResolvedValue({ id: 1, username: 'test-user' }),
    } as unknown as ReturnType<typeof useAuth>);
    vi.spyOn(forumService, 'createThread').mockResolvedValue({
      id: '12',
      slug: 'my-topic',
      status: 'published',
    });
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await submit();
    await screen.findAllByText('Network down');
    await submit();
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalledTimes(2));

    expect(typeof keyOf(0)).toBe('string');
    expect(keyOf(1)).toBe(keyOf(0));
  });

  it('sends a new key when the topic changed after a failure', async () => {
    vi.spyOn(forumService, 'createThread')
      .mockRejectedValueOnce(new Error('Failed to fetch'))
      .mockResolvedValueOnce({ id: '12', slug: 'my-topic', status: 'published' });
    renderPage();
    await screen.findByText('Plant Care');
    await userEvent.type(screen.getByLabelText(/title/i), 'My Topic');
    await userEvent.type(screen.getByLabelText('body'), 'hello');
    await submit();
    await screen.findAllByText('Failed to fetch');
    await userEvent.type(screen.getByLabelText(/title/i), '!');
    await submit();
    await waitFor(() => expect(forumService.createThread).toHaveBeenCalledTimes(2));

    expect(typeof keyOf(1)).toBe('string');
    expect(keyOf(1)).not.toBe(keyOf(0));
  });
});
