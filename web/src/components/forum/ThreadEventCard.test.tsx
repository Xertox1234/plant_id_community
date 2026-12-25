import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, useLocation } from 'react-router-dom';
import { useState } from 'react';
import ThreadEventCard from './ThreadEventCard';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import { createEventDate as date, createThreadEvent as card } from '../../tests/eventUtils';
import type { EventDateRow, ThreadEvent } from '../../types/events';

vi.mock('../../services/eventsService', async (orig) => ({
  ...(await orig<typeof import('../../services/eventsService')>()),
  eventsService: { reply: vi.fn() },
}));
const reply = vi.mocked(eventsService.reply);
const refused = (code: string, message: string) =>
  new EventRequestError('refused', message, { status: 409, code });

const THREAD = '/forum/3-meetups/12-market?page=2#post-9';

function Location() {
  const { pathname, state } = useLocation();
  return <output data-testid="location">{JSON.stringify([pathname, state])}</output>;
}

/** The page's part: it keeps the event, and `next` is what a new read finds. */
function Host({
  event,
  next,
  signedIn,
}: {
  event: ThreadEvent;
  next?: ThreadEvent;
  signedIn: boolean;
}) {
  const [shown, setShown] = useState(event);
  const change = (uuid: string, partial: Partial<EventDateRow>) =>
    setShown((e) =>
      e.status !== 'removed' && e.next_date?.uuid === uuid
        ? { ...e, next_date: { ...e.next_date, ...partial } }
        : e
    );
  return (
    <ThreadEventCard
      event={shown}
      signedIn={signedIn}
      onDateChange={change}
      onReload={async () => {
        if (next) setShown(next);
      }}
    />
  );
}

function show(
  event: ThreadEvent,
  { next, signedIn = true }: { next?: ThreadEvent; signedIn?: boolean } = {}
) {
  return render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={[THREAD]}>
        <main>
          <Host event={event} next={next} signedIn={signedIn} />
        </main>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
}

const main = () => screen.getByRole('main');
const attending = () => screen.getByRole('button', { name: 'Attending' });
const notAttending = () => screen.getByRole('button', { name: 'Not attending' });
const announced = () => document.querySelector('[data-announcer="assertive"]');
const politely = () => document.querySelector('[data-announcer="polite"]');
const noButtons = () => expect(screen.queryByRole('button')).not.toBeInTheDocument();

beforeEach(() => {
  vi.setSystemTime(new Date('2026-12-25T18:00:00Z'));
  return () => vi.useRealTimers();
});

describe('ThreadEventCard: what it says', () => {
  it('shows the next date, the place, how it repeats and how many attend', () => {
    show(card());
    expect(
      screen.getByRole('heading', { level: 2, name: 'Riverside Farmers Market' })
    ).toBeInTheDocument();
    expect(screen.getByText(/^Sat, Dec 26, 9:00 AM to 3:00 PM/)).toBeInTheDocument();
    expect(screen.getByText('Riverside Community Hall, Calgary, AB')).toBeInTheDocument();
    expect(screen.getByText('Every Saturday until Apr 24, 2027')).toBeInTheDocument();
    expect(screen.getByText('18 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByRole('link', { name: 'View event' })).toHaveAttribute(
      'href',
      '/events/riverside-market-a1b2c3'
    );
  });

  it('says so of an all-day event and of an online one', () => {
    const allDay = date('2026-12-26', {
      local_start: '2026-12-26T00:00',
      local_end: '2026-12-28T00:00',
    });
    show(card({ all_day: true, is_online: true, next_date: allDay, repeat_text: '' }));
    expect(screen.getByText('Sat, Dec 26 to Sun, Dec 27, All day')).toBeInTheDocument();
    expect(screen.getByText('Online')).toBeInTheDocument();
    expect(main()).not.toHaveTextContent('Riverside Community Hall');
  });

  it('shows the reply already given', () => {
    show(card({ next_date: date('2026-12-26', { my_reply: 'not_attending' }) }));
    expect(notAttending()).toHaveAttribute('aria-pressed', 'true');
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
  });

  it.each(['Attending', 'Not attending'])(
    'sends a signed-out reader who presses %s to log in and back to the same place',
    async (name) => {
      show(card(), { signedIn: false });
      expect(screen.getByText('18 attending. Log in to reply.')).toBeInTheDocument();
      const button = screen.getByRole('button', { name });
      expect(button).not.toHaveAttribute('aria-pressed');
      await userEvent.click(button);
      expect(JSON.parse(screen.getByTestId('location').textContent!)).toEqual([
        '/login',
        { from: { pathname: '/forum/3-meetups/12-market', search: '?page=2', hash: '#post-9' } },
      ]);
      expect(reply).not.toHaveBeenCalled();
    }
  );

  it.each([false, true])('shows a cancelled event, all over: %s', (ended) => {
    show(card({ status: 'cancelled', ended, next_date: null, last_date: date('2026-12-19') }));
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
    expect(main()).not.toHaveTextContent(/is over|last date|attending|Every Saturday/);
    expect(screen.getByRole('link', { name: 'View event' })).toBeInTheDocument();
    noButtons();
  });

  it.each([
    ['Every Saturday until Dec 19, 2026', 'The last date was Sat, Dec 19.'],
    ['', 'It was on Sat, Dec 19.'],
  ])('shows an event that is over, repeating "%s"', (repeat_text, line) => {
    show(card({ ended: true, next_date: null, last_date: date('2026-12-19'), repeat_text }));
    expect(screen.getByText('This event is over')).toBeInTheDocument();
    expect(screen.getByText(line)).toBeInTheDocument();
    noButtons();
  });

  it('leaves the last date out when there was none', () => {
    show(card({ ended: true, next_date: null }));
    expect(screen.getByText('This event is over')).toBeInTheDocument();
    expect(main()).not.toHaveTextContent(/It was on|The last date was/);
  });

  it('says when no dates are on', () => {
    show(card({ next_date: null }));
    expect(screen.getByText('No dates are on right now')).toBeInTheDocument();
    noButtons();
  });

  it('says when the event was removed, and nothing else', () => {
    show({ status: 'removed' });
    expect(main()).toHaveTextContent(/^The event this thread was about was removed\.$/);
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
  });
});

describe('ThreadEventCard: replying', () => {
  it('shows the reply at once, then the count the API gives, for one request', async () => {
    let answer!: (value: { attending_count: number; my_reply: 'attending' }) => void;
    reply.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    show(card());
    await userEvent.click(attending());
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
    await userEvent.click(notAttending());
    expect(reply.mock.calls).toEqual([['riverside-market-a1b2c3', '2026-12-26', 'attending']]);
    answer({ attending_count: 25, my_reply: 'attending' });
    expect(await screen.findByText('25 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
  });

  it('withdraws the reply when it is pressed again', async () => {
    reply.mockResolvedValue({ attending_count: 17, my_reply: null });
    show(card({ next_date: date('2026-12-26', { my_reply: 'attending' }) }));
    await userEvent.click(attending());
    expect(reply).toHaveBeenCalledWith('riverside-market-a1b2c3', '2026-12-26', null);
    expect(await screen.findByText('17 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
  });

  it('goes back, with the reason, when the reply is refused', async () => {
    reply.mockRejectedValue(
      new EventRequestError('offline', 'Check your connection and try again.')
    );
    show(card(), { next: { status: 'removed' } });
    await userEvent.click(attending());
    const text = 'Your reply was not saved. Check your connection and try again.';
    await waitFor(() => expect(main()).toHaveTextContent(text));
    expect(announced()).toHaveTextContent(text);
    // Nothing says that the event changed, so it is not read again.
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
  });

  it.each<[string, Error]>([
    ['cancelled', refused('not_live', 'This event has been cancelled or removed.')],
    ['over', refused('date_over', 'This date is over.')],
    ['removed', new EventGone()],
  ])('turns to %s, says so aloud and keeps the focus', async (state, error) => {
    reply.mockRejectedValue(error);
    const next: ThreadEvent =
      state === 'removed'
        ? { status: 'removed' }
        : card({
            next_date: null,
            status: state === 'cancelled' ? 'cancelled' : 'live',
            ended: state === 'over',
          });
    show(card(), { next });
    await userEvent.click(attending());
    const text =
      state === 'removed'
        ? 'The event this thread was about was removed.'
        : `This event is ${state}`;
    await waitFor(() => expect(screen.getByText(text)).toHaveFocus());
    expect(announced()).toHaveTextContent(
      error instanceof EventGone ? 'The date you replied to was taken off.' : error.message
    );
    noButtons();
  });

  it('moves to the next date, and names the one that was refused', async () => {
    reply.mockRejectedValue(refused('date_cancelled', 'This date is cancelled.'));
    show(card(), { next: card({ next_date: date('2027-01-02') }) });
    await userEvent.click(attending());
    expect(await screen.findByText(/^Sat, Jan 2, 2027, 9:00 AM/)).toBeInTheDocument();
    expect(main()).toHaveTextContent('Saturday, December 26: This date is cancelled.');
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(attending()).toHaveFocus();
    // The focus did not move, so nothing else tells a screen reader of the new date.
    await waitFor(() =>
      expect(politely()).toHaveTextContent(
        /^Next date: Saturday, January 2, 2027, 9:00 AM to 3:00 PM/
      )
    );
    expect(announced()).toHaveTextContent('This date is cancelled.');
  });

  it('keeps the message when the new read fails', async () => {
    reply.mockRejectedValue(refused('date_cancelled', 'This date is cancelled.'));
    show(card());
    await userEvent.click(attending());
    await waitFor(() => expect(main()).toHaveTextContent('This date is cancelled.'));
    expect(main()).not.toHaveTextContent('No dates are on');
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(politely()).toBeEmptyDOMElement();
  });

  it.each([
    ['failed', date('2026-12-26')],
    ['brought another date', date('2027-01-02')],
  ])('leaves the focus alone when it is cancelled long after a read that %s', async (_, next) => {
    reply.mockRejectedValue(refused('date_cancelled', 'This date is cancelled.'));
    const read = vi.fn().mockResolvedValue(undefined);
    const at = (event: ThreadEvent) => (
      <AnnouncerProvider>
        <MemoryRouter>
          <ThreadEventCard event={event} signedIn onDateChange={vi.fn()} onReload={read} />
        </MemoryRouter>
      </AnnouncerProvider>
    );
    const { rerender } = render(at(card()));
    await userEvent.click(attending());
    await waitFor(() => expect(read).toHaveBeenCalled());
    rerender(at(card({ next_date: next })));
    await act(async () => {});
    act(() => attending().blur());
    rerender(at(card({ status: 'cancelled', next_date: null })));
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
    expect(document.body).toHaveFocus();
  });
});
