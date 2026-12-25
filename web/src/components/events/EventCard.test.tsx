import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEvent, fireEvent, render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import EventCard from './EventCard';
import type { DateCard, EventSummary } from '../../types/events';

const event: EventSummary = {
  slug: 'riverside-market-a1b2c3',
  title: 'Riverside Farmers Market',
  cover_url: null,
  category: { slug: 'farmers-market', name: 'Farmers market' },
  venue_name: 'Riverside Hall',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  is_online: false,
  timezone: 'America/Edmonton',
  all_day: false,
  status: 'live',
  repeat_text: '',
  host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
};
const row: DateCard = {
  uuid: 'd-1',
  starts_at: '2026-12-26T15:00:00Z',
  ends_at: '2026-12-26T21:00:00Z',
  local_start: '2026-12-26T09:00',
  local_end: '2026-12-26T15:00',
  local_date: '2026-12-26',
  cancelled: false,
  note: 'Indoors today',
  attending_count: 18,
  my_reply: null,
  event,
};
const NOW = new Date('2026-12-24T18:00:00Z');

function renderCard(
  over: Partial<DateCard> = {},
  ev: Partial<EventSummary> = {},
  onOpen?: () => void
) {
  render(
    <MemoryRouter>
      <EventCard row={{ ...row, ...over, event: { ...event, ...ev } }} now={NOW} onOpen={onOpen} />
    </MemoryRouter>
  );
  return screen.getByRole('link');
}
afterEach(() => {
  vi.unstubAllEnvs();
});

describe('EventCard', () => {
  it('links to its own date and says when, where, who and how many', () => {
    const link = renderCard();
    expect(link).toHaveAttribute('href', '/events/riverside-market-a1b2c3?date=d-1');
    expect(link).toHaveTextContent('9:00 AM · Indoors today');
    expect(link).toHaveTextContent('Calgary, AB · Riverside Hall');
    expect(link).toHaveTextContent('riverside_market');
    expect(link).not.toHaveTextContent('Rita');
    expect(link).toHaveTextContent('18 attending');
  });

  it('says Cancelled in words, with the reason and no head count', () => {
    const link = renderCard({ cancelled: true, note: 'Hall closed', my_reply: 'attending' });
    expect(screen.getByText('Cancelled')).toBeInTheDocument();
    expect(screen.getAllByText('Hall closed')).toHaveLength(1);
    expect(link).not.toHaveTextContent(/attending/i);
  });

  it('shows the viewer their own reply', () => {
    renderCard({ my_reply: 'attending' });
    expect(screen.getByText('Attending')).toBeInTheDocument();
  });

  it('gives an online event in the viewer’s time, without a place', () => {
    vi.stubEnv('TZ', 'America/Los_Angeles');
    const link = renderCard({}, { is_online: true, venue_name: '', city: '', region: '' });
    expect(link).toHaveTextContent('7:00 AM your time');
    expect(link).toHaveTextContent('Online');
  });

  it('leaves out the part of a place it does not have', () => {
    renderCard({}, { city: '', region: '' });
    expect(screen.getByText('Riverside Hall')).toBeInTheDocument();
  });

  it.each([
    ['farmers-market', 'sage'],
    ['market', 'orchid'],
    ['store-promo', 'pollen'],
    ['other', 'bloom'],
    ['added-by-an-admin', 'bloom'],
  ])('stands in for a missing photo in %s', (slug, tone) => {
    const link = renderCard({}, { category: { slug, name: slug } });
    expect(link.querySelector(`[data-tone="${tone}"] svg`)).toBeInTheDocument();
  });

  it('swaps a photo that fails to load for the tile', () => {
    const link = renderCard({}, { cover_url: 'https://media.example.test/cover.jpg' });
    expect(link.querySelector('[data-tone]')).toBeNull();
    fireEvent.error(link.querySelector('img[src$="cover.jpg"]')!);
    expect(link.querySelector('[data-tone="sage"]')).toBeInTheDocument();
  });

  it('hands a plain click to onOpen, and leaves a new-tab click to the browser', () => {
    const onOpen = vi.fn();
    const link = renderCard({}, {}, onOpen);
    const plain = createEvent.click(link);
    fireEvent(link, plain);
    expect(onOpen).toHaveBeenCalledTimes(1);
    expect(plain.defaultPrevented).toBe(true);

    // jsdom cannot open a tab: stop the click once the card has let it pass.
    let prevented = true;
    const stop = (e: Event) => {
      prevented = e.defaultPrevented;
      e.preventDefault();
    };
    window.addEventListener('click', stop, { once: true });
    fireEvent.click(link, { metaKey: true });
    expect(prevented).toBe(false);
    expect(onOpen).toHaveBeenCalledTimes(1);
  });
});
