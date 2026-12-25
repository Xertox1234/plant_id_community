import { useState } from 'react';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, describe, expect, it, vi, type MockInstance } from 'vitest';
import * as forumService from '../../services/forumService';
import ForumField from './ForumField';
import type { Category } from '../../types/forum';

vi.mock('../../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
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

function Field({ error, onChange }: { error?: string; onChange?: (value: string) => void }) {
  const [value, setValue] = useState('');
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
});
