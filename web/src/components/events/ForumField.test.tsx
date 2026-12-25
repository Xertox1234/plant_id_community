import { useState } from 'react';
import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, describe, expect, it, vi, type MockInstance } from 'vitest';
import { refreshSession } from '../../services/authService';
import * as forumService from '../../services/forumService';
import ForumField from './ForumField';
import type { Category } from '../../types/forum';

vi.mock('../../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));
vi.mock('../../services/authService', async (orig) => ({
  ...(await orig<typeof import('../../services/authService')>()),
  refreshSession: vi.fn(async () => 'ok' as const),
}));

const CAN = { can_post: true, can_reply: true, can_poll: true, can_attach: true };
const category = (name: string, forums: [slug: string, name: string][]): Category => ({
  id: name,
  name,
  slug: name.toLowerCase(),
  thread_count: 0,
  post_count: 0,
  last_post_at: null,
  forums: forums.map(([slug, forumName]) => ({
    id: slug,
    name: forumName,
    slug,
    created_at: '',
    capabilities: CAN,
  })),
});
const ROWS = [
  category('Calgary', [
    ['meetups', 'Meetups'],
    ['swaps', 'Plant swaps'],
  ]),
  category('Edmonton', [['meetups-north', 'Meetups']]),
];

interface HarnessProps {
  initial?: string;
  error?: string;
  onChange?: (value: string) => void;
}

function Field({ initial = '', error, onChange }: HarnessProps) {
  const [value, setValue] = useState(initial);
  return (
    <ForumField
      id="f"
      value={value}
      error={error}
      onChange={(next) => {
        setValue(next);
        onChange?.(next);
      }}
    />
  );
}

const select = () => screen.getByRole<HTMLSelectElement>('combobox', { name: 'Forum' });
const options = () => Array.from(select().options, (option) => option.textContent);

describe('ForumField', () => {
  let fetch: MockInstance<typeof forumService.fetchCategories>;

  beforeEach(() => {
    vi.restoreAllMocks();
    fetch = vi.spyOn(forumService, 'fetchCategories');
  });

  it('is a disabled select while the list loads', () => {
    fetch.mockReturnValue(new Promise(() => {}));
    render(<Field />);
    expect(select()).toBeDisabled();
    expect(options()).toEqual(['Loading...']);
  });

  it('offers each forum by its slug, naming the category of those that share a name', async () => {
    fetch.mockResolvedValue(ROWS);
    const onChange = vi.fn();
    render(<Field onChange={onChange} />);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(options()).toEqual([
      'Pick a forum',
      'Meetups (Calgary)',
      'Plant swaps',
      'Meetups (Edmonton)',
    ]);
    expect(select()).toHaveValue('');
    expect(select()).not.toHaveAttribute('aria-invalid');
    await userEvent.selectOptions(select(), 'Meetups (Edmonton)');
    expect(onChange).toHaveBeenCalledWith('meetups-north');
    expect(select()).toHaveValue('meetups-north');
  });

  it('ties its error to the select', async () => {
    fetch.mockResolvedValue(ROWS);
    render(<Field error="Pick a forum for the thread." />);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveAttribute('aria-invalid', 'true');
    expect(select()).toHaveAccessibleDescription('Pick a forum for the thread.');
    expect(select()).toHaveAttribute('data-field', 'forum');
  });

  it('says when there is no forum to post in', async () => {
    fetch.mockResolvedValue([]);
    render(<Field />);
    expect(await screen.findByText('There’s no forum you can post in.')).toBeInTheDocument();
    expect(select()).toBeDisabled();
    expect(select()).toHaveAccessibleDescription('There’s no forum you can post in.');
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });

  it('does not take the focus for a list that loaded at the first try', async () => {
    fetch.mockResolvedValue(ROWS);
    render(<Field />);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(document.body).toHaveFocus();
  });

  it('offers a retry when the list did not load, keeping focus through it', async () => {
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockResolvedValue(ROWS);
    render(<Field />);
    expect(await screen.findByRole('alert')).toHaveTextContent('The forums didn’t load.');
    expect(select()).toBeDisabled();
    const again = screen.getByRole('button', { name: 'Try again' });

    await userEvent.click(again);
    expect(await screen.findByRole('alert')).toBeInTheDocument();
    expect(again).toHaveFocus();

    await userEvent.click(again);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveFocus();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  it('says that there is no forum when a retry finds none, and keeps the focus', async () => {
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockResolvedValue([]);
    render(<Field />);
    // There before its text is, or the text is not read out.
    const status = await screen.findByRole('status');
    expect(status).toBeEmptyDOMElement();
    await userEvent.click(await screen.findByRole('button', { name: 'Try again' }));
    const none = await screen.findByText('There’s no forum you can post in.');
    expect(status).toContainElement(none);
    await waitFor(() => expect(none).toHaveFocus());
  });

  it('gives up a forum that the list does not have, once it has loaded', async () => {
    let answer!: (rows: Category[]) => void;
    fetch.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    const onChange = vi.fn();
    render(<Field initial="closed-since" onChange={onChange} />);
    expect(onChange).not.toHaveBeenCalled();
    await act(async () => answer(ROWS));
    expect(onChange).toHaveBeenCalledExactlyOnceWith('');
    expect(select()).toHaveValue('');
  });

  it('keeps a forum that the list has', async () => {
    fetch.mockResolvedValue(ROWS);
    const onChange = vi.fn();
    render(<Field initial="swaps" onChange={onChange} />);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveValue('swaps');
    expect(onChange).not.toHaveBeenCalled();
  });

  // What the picker shows is what is sent.
  it('shows that a forum is held when the list did not load', async () => {
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockResolvedValue(ROWS);
    const onChange = vi.fn();
    render(<Field initial="swaps" onChange={onChange} />);
    expect(select()).toHaveDisplayValue('The forum you picked');
    await screen.findByRole('alert');
    expect(select()).toHaveDisplayValue('The forum you picked');
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveDisplayValue('Plant swaps');
    expect(options()).not.toContain('The forum you picked');
    expect(onChange).not.toHaveBeenCalled();
  });

  it('keeps a forum when the answer may have been a guest’s', async () => {
    vi.mocked(refreshSession).mockResolvedValueOnce('unavailable');
    fetch.mockResolvedValueOnce([]);
    fetch.mockResolvedValue(ROWS);
    const onChange = vi.fn();
    render(<Field initial="swaps" onChange={onChange} />);
    expect(await screen.findByRole('alert')).toHaveTextContent('The forums didn’t load.');
    expect(screen.queryByText(/no forum you can post in/)).not.toBeInTheDocument();
    expect(select()).toHaveDisplayValue('The forum you picked');
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveDisplayValue('Plant swaps');
    expect(onChange).not.toHaveBeenCalled();
  });

  it('shows a refused forum that the list does not have, until another is picked', async () => {
    fetch.mockResolvedValue(ROWS);
    render(<Field initial="closed-since" error="You can't post in that forum. Pick another." />);
    await waitFor(() => expect(select()).toBeEnabled());
    expect(select()).toHaveDisplayValue('The forum you picked');
    await userEvent.selectOptions(select(), 'swaps');
    expect(select()).toHaveDisplayValue('Plant swaps');
    expect(options()).not.toContain('The forum you picked');
  });
});
