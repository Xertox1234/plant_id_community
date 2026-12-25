import type { ComponentProps } from 'react';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import { describe, expect, it, vi } from 'vitest';
import EventDiscussion from './EventDiscussion';
import type { ThreadError } from '../../types/events';

const show = (props: Partial<ComponentProps<typeof EventDiscussion>>) =>
  render(
    <MemoryRouter>
      <EventDiscussion
        discussion={{ state: 'available' }}
        failure={null}
        onStart={vi.fn()}
        {...props}
      />
    </MemoryRouter>
  );
const open = (replies: number) => ({
  state: 'open' as const,
  url: '/forum/2-meetups/1-market',
  place: 'Local meetups',
  replies,
});

describe('EventDiscussion', () => {
  it('links to an open thread, with its forum and replies', () => {
    show({ discussion: open(2) });
    const link = screen.getByRole('link', {
      name: 'Talk about it in the forum Local meetups, 2 replies',
    });
    expect(link).toHaveAttribute('href', '/forum/2-meetups/1-market');
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });

  it.each([
    [0, 'Local meetups, 0 replies'],
    [1, 'Local meetups, 1 reply'],
    [1204, 'Local meetups, 1,204 replies'],
  ])('counts %i', (replies, text) => {
    show({ discussion: open(replies) });
    expect(screen.getByText(text)).toBeInTheDocument();
  });

  it('offers to start one', async () => {
    const onStart = vi.fn();
    show({ onStart });
    await userEvent.click(
      screen.getByRole('button', {
        name: 'Create a forum thread Give people a place to ask questions',
      })
    );
    expect(onStart).toHaveBeenCalledOnce();
  });

  it.each([
    [
      'pending' as const,
      'Thread awaiting approval',
      'A moderator checks it first. Only you see this. Your event is live.',
    ],
    [
      'hidden' as const,
      'Thread hidden by a moderator',
      'Only you see this. Your event is still live.',
    ],
  ])('says that one is %s, with nothing to press', (state, title, text) => {
    show({ discussion: { state } });
    expect(screen.getByText(title)).toBeInTheDocument();
    expect(screen.getByText(text)).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
  });

  it.each<[ThreadError['code'], string, string]>([
    [
      'rate_limited',
      'Too many.',
      'Your event is live. You’ve started several threads in the last hour, so try this one later.',
    ],
    [
      'failed',
      "The forum thread couldn't be started. Try again later.",
      'Your event is live. Something went wrong with the thread, so try it again.',
    ],
    [
      'too_long',
      'No.',
      'Your event is live. Its description is too long for a forum post, so shorten it first.',
    ],
  ])('says why it was not created with the event: %s, %s', async (code, message, text) => {
    const onStart = vi.fn();
    show({ failure: { code, message }, onStart });
    expect(screen.getByText('The forum thread wasn’t created')).toBeInTheDocument();
    expect(screen.getByText(text)).toBeInTheDocument();
    expect(screen.queryByText('Create a forum thread')).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(onStart).toHaveBeenCalledOnce();
  });
});
