import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import EditEventPage from './EditEventPage';
import EventPage from './EventPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import { coverUploads } from '../../utils/eventCover';
import type { EventDateRow, EventDetail, EventOptions } from '../../types/events';

const auth = vi.hoisted(() => ({
  user: { id: 7, username: 'riverside_market' },
  isAuthenticated: true,
  isLoading: false,
}));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../../services/eventsService')>();
  return {
    ...actual,
    eventsService: {
      options: vi.fn(),
      get: vi.fn(),
      update: vi.fn(),
      setCover: vi.fn(),
      removeCover: vi.fn(),
      attendees: vi.fn(),
      calendarUrl: actual.eventsService.calendarUrl,
    },
  };
});
const service = vi.mocked(eventsService);
const { update, setCover, removeCover } = service;

const OPTIONS: EventOptions = {
  // A host whose premium has ended still edits.
  can_create: false,
  has_hosted: true,
  categories: [
    { slug: 'farmers-market', name: 'Farmers market' },
    { slug: 'other', name: 'Other' },
  ],
  countries: [{ code: 'CA', name: 'Canada', regions: [{ code: 'AB', name: 'Alberta' }] }],
  cities: [],
};
const offline = new EventRequestError('offline', 'Check your connection and try again.');
const refused = (code: string, message: string, field?: string) =>
  new EventRequestError('refused', message, {
    status: 409,
    code,
    field: field ?? null,
    fields: field ? { [field]: message } : {},
  });
const photo = new File(['x'], 'market.jpg', { type: 'image/jpeg' });
const COVER = 'https://media.example.com/old.jpg';

const SLUG = 'riverside-market-a1b2c3';
const date = (day: string, over: Partial<EventDateRow> = {}): EventDateRow => ({
  uuid: day,
  starts_at: `${day}T15:00:00Z`,
  ends_at: `${day}T21:00:00Z`,
  local_start: `${day}T09:00`,
  local_end: `${day}T15:00`,
  local_date: day,
  cancelled: false,
  note: '',
  attending_count: 18,
  my_reply: null,
  can_restore: false,
  ...over,
});
const DEC26 = date('2026-12-26');
const JAN2 = date('2027-01-02');

/** Every Saturday since Dec 19, which is over: it is Dec 24. */
const weekly = (over: Partial<EventDetail> = {}): EventDetail => ({
  slug: SLUG,
  title: 'Riverside Farmers Market',
  cover_url: null,
  category: { slug: 'farmers-market', name: 'Farmers market' },
  venue_name: 'Riverside Hall',
  address: '1180 Bow Trail',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  is_online: false,
  timezone: 'America/Edmonton',
  all_day: false,
  status: 'live',
  repeat_text: 'Every Saturday until Apr 24, 2027',
  host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
  description: 'Thirty growers.',
  online_url: '',
  external_url: '',
  repeat: { interval: 1, weekdays: [5], until: '2027-04-24' },
  start_date: '2026-12-19',
  start_time: '09:00',
  end_date: '2026-12-19',
  end_time: '15:00',
  can_edit: true,
  can_restore: false,
  cancel_scope: null,
  has_reported: false,
  next_date: DEC26,
  upcoming_dates: [DEC26, JAN2],
  upcoming_dates_count: 2,
  past_dates: [date('2026-12-19')],
  discussion: null,
  ...over,
});
const single = (over: Partial<EventDetail> = {}) =>
  weekly({
    repeat: null,
    repeat_text: '',
    start_date: '2026-12-26',
    end_date: '2026-12-26',
    upcoming_dates: [DEC26],
    upcoming_dates_count: 1,
    past_dates: [],
    ...over,
  });

function Location() {
  const { pathname, search, state } = useLocation();
  const navigate = useNavigate();
  return (
    <>
      <output data-testid="location">{pathname + search}</output>
      <output data-testid="state">{JSON.stringify(state)}</output>
      <button onClick={() => void navigate('/forum')}>Sidebar</button>
    </>
  );
}
const url = () => screen.getByTestId('location').textContent;
const state = () => JSON.parse(screen.getByTestId('state').textContent || 'null');

async function open(event: EventDetail, search = '', from: unknown = null) {
  service.get.mockResolvedValue(event);
  render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={[{ pathname: `/events/${SLUG}/edit`, search, state: from }]}>
        <Routes>
          <Route path="/events/:slug/edit" element={<EditEventPage />} />
          <Route path="/events/:slug" element={<EventPage />} />
          <Route path="*" element={<p>Elsewhere</p>} />
        </Routes>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
  await waitFor(() => expect(screen.queryByText('Loading the form')).not.toBeInTheDocument());
}

const field = (name: string | RegExp) => screen.getByLabelText<HTMLInputElement>(name);
const set = (name: string | RegExp, value: string) =>
  fireEvent.change(field(name), { target: { value } });
const press = (name: string | RegExp) => userEvent.click(screen.getByRole('button', { name }));
const save = () => press('Save changes');
const toggle = (name: string) => screen.getByRole('switch', { name });
const shown = { ignore: '[data-announcer]' };
const onEventPage = () => waitFor(() => expect(url()).toBe(`/events/${SLUG}`));
const picture = (src: string) => document.querySelector(`img[src="${src}"]`);

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  vi.stubGlobal(
    'URL',
    Object.assign(URL, { createObjectURL: () => 'blob:photo', revokeObjectURL: () => {} })
  );
  auth.user = { id: 7, username: 'riverside_market' };
  service.options.mockResolvedValue(OPTIONS);
  service.attendees.mockResolvedValue({ results: [], next: null });
  for (const call of [update, setCover, removeCover]) call.mockReset();
  update.mockResolvedValue(weekly());
});
afterEach(() => {
  act(() => coverUploads.drop(SLUG));
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('EditEventPage: who may', () => {
  it('sends someone who cannot edit to the event', async () => {
    await open(weekly({ can_edit: false }), '?date=2027-01-02', { list: '?city=x' });
    await waitFor(() => expect(url()).toBe(`/events/${SLUG}?date=2027-01-02`));
    expect(state()).toEqual({ list: '?city=x' });
  });

  it('opens an event with no host for staff', async () => {
    auth.user = { id: 1, username: 'moderator' };
    const host = { username: '[deleted]', display_name: 'Deleted member', avatar_url: null };
    await open(single({ host }));
    set('Name', 'Station Hall market');
    await save();
    expect(update).toHaveBeenCalledWith(SLUG, { title: 'Station Hall market' });
    await onEventPage();
    const news = await screen.findByText('Your changes are saved.', shown);
    await waitFor(() => expect(news).toHaveFocus());
  });

  it('says when the event is not there', async () => {
    service.get.mockRejectedValue(new EventGone());
    render(
      <AnnouncerProvider>
        <MemoryRouter initialEntries={[`/events/${SLUG}/edit`]}>
          <Routes>
            <Route path="/events/:slug/edit" element={<EditEventPage />} />
          </Routes>
        </MemoryRouter>
      </AnnouncerProvider>
    );
    expect(
      await screen.findByRole('heading', { name: 'This event isn’t available' })
    ).toBeInTheDocument();
  });

  it('tries again when the event did not load', async () => {
    service.get.mockRejectedValueOnce(offline);
    render(
      <AnnouncerProvider>
        <MemoryRouter initialEntries={[`/events/${SLUG}/edit`]}>
          <Routes>
            <Route path="/events/:slug/edit" element={<EditEventPage />} />
          </Routes>
        </MemoryRouter>
      </AnnouncerProvider>
    );
    await screen.findByText('The form didn’t load');
    service.get.mockResolvedValue(weekly());
    await press('Try again');
    expect(await screen.findByLabelText('Name')).toHaveValue('Riverside Farmers Market');
  });
});

describe('EditEventPage: saving', () => {
  it('sends what changed and nothing else, then shows the event as it now is', async () => {
    await open(weekly(), '?date=2027-01-02', { list: '?city=x', panel: true });
    expect(screen.getByText(/Changes apply to all upcoming dates/)).toBeInTheDocument();
    set('Name', 'Riverside Winter Market');
    service.get.mockResolvedValue(weekly({ title: 'Riverside Winter Market' }));
    await save();
    expect(update).toHaveBeenCalledTimes(1);
    expect(update).toHaveBeenCalledWith(SLUG, { title: 'Riverside Winter Market' });
    expect(
      await screen.findByRole('heading', { level: 1, name: 'Riverside Winter Market' })
    ).toBeInTheDocument();
    expect(url()).toBe(`/events/${SLUG}?date=2027-01-02`);
    const news = await screen.findByText('Your changes are saved.', shown);
    await waitFor(() => expect(news).toHaveFocus());
    // Told once, and the way back to the list is still there.
    await waitFor(() => expect(state()).toEqual({ list: '?city=x', panel: true }));
  });

  it('a new time on a series that has started leaves its first date where it was', async () => {
    await open(weekly());
    expect(field('First date')).toHaveValue('2026-12-19');
    set('Start time', '10:00');
    await save();
    expect(update).toHaveBeenCalledWith(SLUG, { start_time: '10:00' });
  });

  it('with nothing changed sends nothing, and does not say that it saved', async () => {
    await open(weekly());
    await save();
    await onEventPage();
    expect(update).not.toHaveBeenCalled();
    const news = await screen.findByText('You didn’t change anything.', shown);
    await waitFor(() => expect(news).toHaveFocus());
    expect(screen.queryByText(/saved/)).not.toBeInTheDocument();
  });

  it('keeps no draft', async () => {
    sessionStorage.clear();
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    expect(sessionStorage).toHaveLength(0);
  });

  it('asks before unsaved changes are left', async () => {
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave without saving?' })).toHaveTextContent(
      'What you’ve changed won’t be saved.'
    );
    await press('Keep editing');
    await userEvent.click(screen.getByRole('link', { name: 'Back to event' }));
    await press('Leave');
    expect(url()).toBe(`/events/${SLUG}`);
    expect(update).not.toHaveBeenCalled();
  });

  it('shows what is wrong in the words of an edit', async () => {
    await open(weekly());
    set('Name', '');
    await save();
    expect(
      screen.getByText('One thing needs fixing before you can save.', shown)
    ).toBeInTheDocument();
    expect(field('Name')).toHaveFocus();
    expect(update).not.toHaveBeenCalled();
  });
});

describe('EditEventPage: refusals', () => {
  it('says that the event was removed, and keeps what was typed', async () => {
    update.mockRejectedValue(new EventGone());
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    await save();
    expect(await screen.findByText(/This event has been removed/, shown)).toBeInTheDocument();
    expect(field('Name')).toHaveValue('Riverside Winter Market');
  });

  it('does not claim anything when the answer is lost, on leaving either', async () => {
    update.mockRejectedValueOnce(offline);
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    await save();
    expect(await screen.findByText(/couldn’t confirm that your changes were saved/, shown));
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave this page?' })).toHaveTextContent(
      /may already/
    );
    await press('Keep editing');
    await save();
    expect(update.mock.calls[1]).toEqual(update.mock.calls[0]);
    await onEventPage();
  });

  it('puts back what a save without an answer may have changed', async () => {
    update.mockRejectedValueOnce(offline);
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    await save();
    await screen.findByText(/couldn’t confirm/, shown);
    set('Name', 'Riverside Farmers Market');
    await save();
    expect(update).toHaveBeenLastCalledWith(SLUG, { title: 'Riverside Farmers Market' });
  });

  it('still asks on leaving when what may have been saved was put back', async () => {
    update.mockRejectedValueOnce(offline);
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    await save();
    await screen.findByText(/couldn’t confirm/, shown);
    set('Name', 'Riverside Farmers Market');
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave this page?' })).toBeInTheDocument();
  });

  it('puts a refusal beside its input, all day included', async () => {
    update.mockRejectedValueOnce(
      refused('already_started', 'This has already started.', 'all_day')
    );
    await open(single());
    await userEvent.click(toggle('All day'));
    await save();
    expect(await screen.findByText('This has already started.', shown)).toBeInTheDocument();
    await waitFor(() => expect(toggle('All day')).toHaveFocus());
    expect(toggle('All day')).toHaveAccessibleDescription(/already started/);
  });

  it('an event cancelled meanwhile gets its dates back and keeps the other changes', async () => {
    update.mockRejectedValueOnce(refused('event_cancelled', 'Put the event back on first.'));
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    set('Start time', '10:00');
    await save();
    expect(await screen.findByText(/cancelled while you were editing/, shown)).toBeInTheDocument();
    expect(field('Start time')).toHaveValue('09:00');
    expect(field('Start time')).toBeDisabled();
    expect(screen.getByText(/Your other changes are still here/, shown)).toBeInTheDocument();
    expect(screen.queryByText(/Changes apply to all upcoming dates/)).not.toBeInTheDocument();
    expect(screen.getByText(/it stays cancelled/)).toBeInTheDocument();
    await save();
    expect(update).toHaveBeenLastCalledWith(SLUG, { title: 'Riverside Winter Market' });
  });

  it('claims no other changes when only the dates were changed', async () => {
    update.mockRejectedValueOnce(refused('event_over', 'This event is over.'));
    await open(weekly());
    set('Start time', '10:00');
    await save();
    expect(await screen.findByText(/ended while you were editing/, shown)).toBeInTheDocument();
    expect(screen.queryByText(/other changes/)).not.toBeInTheDocument();
    expect(screen.queryByText(/is told/)).not.toBeInTheDocument();
  });

  it('a cancellation meanwhile drops only the dates of an unanswered save', async () => {
    update
      .mockRejectedValueOnce(offline)
      .mockRejectedValueOnce(refused('event_cancelled', 'Put the event back on first.'));
    await open(weekly());
    set('Name', 'Riverside Winter Market');
    set('Start time', '10:00');
    await save();
    await screen.findByText(/couldn’t confirm/, shown);
    set('Name', 'Riverside Farmers Market');
    await save();
    await screen.findByText(/cancelled while you were editing/, shown);
    await save();
    expect(update).toHaveBeenLastCalledWith(SLUG, { title: 'Riverside Farmers Market' });
  });
});

describe('EditEventPage: dates that cannot change', () => {
  const SCHEDULE = ['First date', 'Start time', 'Ends', 'End time', 'Time zone', 'Last date'];

  it('on a cancelled event, its details still can', async () => {
    await open(weekly({ status: 'cancelled', next_date: null }));
    expect(screen.getByText('Put the event back on to change its dates.')).toBeInTheDocument();
    expect(screen.getByText(/it stays cancelled/)).toBeInTheDocument();
    for (const name of SCHEDULE) expect(field(name)).toBeDisabled();
    expect(toggle('All day')).toBeDisabled();
    expect(toggle('Repeats')).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Saturday' })).toBeDisabled();
    set('Description', 'The hall flooded.');
    await save();
    expect(update).toHaveBeenCalledWith(SLUG, { description: 'The hall flooded.' });
  });

  it('nor on one that is over', async () => {
    await open(
      single({
        next_date: null,
        upcoming_dates: [],
        upcoming_dates_count: 0,
        past_dates: [date('2026-12-19')],
      })
    );
    expect(screen.getByText('This event is over, so its dates can’t change.')).toBeInTheDocument();
    expect(screen.queryByText(/is told/)).not.toBeInTheDocument();
    expect(field('Starts')).toBeDisabled();
    expect(field('Name')).toBeEnabled();
  });
});

describe('EditEventPage: turning repeat off', () => {
  const dialog = () => screen.getByRole('dialog', { name: 'Turn off repeating?' });

  it('asks first, and says which date stays', async () => {
    await open(weekly());
    await userEvent.click(toggle('Repeats'));
    expect(dialog()).toHaveTextContent('Only Sat, Dec 26 stays on.');
    expect(dialog()).toHaveTextContent(/anyone attending them is told/);
    expect(dialog()).not.toHaveTextContent('18');
    await press('Keep repeating');
    expect(toggle('Repeats')).toBeChecked();
    expect(toggle('Repeats')).toHaveFocus();
    expect(field('First date')).toHaveValue('2026-12-19');
  });

  it('keeps the next date on, not the first, which would end the event', async () => {
    await open(weekly());
    await userEvent.click(toggle('Repeats'));
    await press('Turn off');
    expect(toggle('Repeats')).not.toBeChecked();
    expect(field('Starts')).toHaveValue('2026-12-26');
    await save();
    expect(update).toHaveBeenCalledWith(SLUG, {
      start_date: '2026-12-26',
      end_date: '2026-12-26',
      repeat: null,
    });
  });

  it('turned on again, everything is as it was', async () => {
    await open(weekly());
    await userEvent.click(toggle('Repeats'));
    await press('Turn off');
    await userEvent.click(toggle('Repeats'));
    expect(field('First date')).toHaveValue('2026-12-19');
    await save();
    expect(update).not.toHaveBeenCalled();
  });

  it('does not ask where no later date would go', async () => {
    await open(single());
    await userEvent.click(toggle('Repeats'));
    await userEvent.click(toggle('Repeats'));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(toggle('Repeats')).not.toBeChecked();
  });
});

describe('EditEventPage: the photo', () => {
  const NEW = 'https://media.example.com/new.jpg';
  const pick = () => userEvent.upload(screen.getByTestId('event-photo-input'), photo);

  it('is shown, and stays unless changed', async () => {
    await open(weekly({ cover_url: COVER }));
    expect(picture(COVER)).toBeInTheDocument();
    await save();
    await onEventPage();
    expect(setCover).not.toHaveBeenCalled();
    expect(removeCover).not.toHaveBeenCalled();
  });

  it('is replaced once the details are saved', async () => {
    await open(weekly({ cover_url: COVER }));
    await pick();
    expect(picture('blob:photo')).toBeInTheDocument();
    set('Name', 'Riverside Winter Market');
    setCover.mockResolvedValue(weekly({ cover_url: NEW }));
    await save();
    expect(setCover).toHaveBeenCalledWith(SLUG, photo);
    expect(update.mock.invocationCallOrder[0]).toBeLessThan(setCover.mock.invocationCallOrder[0]);
    await onEventPage();
    await waitFor(() => expect(picture(NEW)).toBeInTheDocument());
  });

  it('is not sent when the details are refused, and is still there', async () => {
    update.mockRejectedValue(refused('already_started', 'This has already started.', 'start_date'));
    await open(weekly({ cover_url: COVER }));
    await pick();
    set('Start time', '10:00');
    await save();
    await screen.findByText('This has already started.', shown);
    expect(setCover).not.toHaveBeenCalled();
    expect(picture('blob:photo')).toBeInTheDocument();
  });

  it('says when the details are saved and the photo is not', async () => {
    setCover.mockRejectedValue(offline);
    await open(weekly({ cover_url: COVER }));
    await pick();
    set('Name', 'Riverside Winter Market');
    await save();
    expect(
      await screen.findByText('Your changes are saved, but the photo didn’t upload.', shown)
    ).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Try again' })).toBeInTheDocument();
  });

  it('shows one that was saved before a later one failed', async () => {
    let answer!: (event: EventDetail) => void;
    setCover
      .mockReturnValueOnce(new Promise((resolve) => (answer = resolve)))
      .mockRejectedValueOnce(offline);
    void coverUploads.send(SLUG, new File(['y'], 'first.jpg', { type: 'image/jpeg' }));
    await open(weekly({ cover_url: COVER }));
    await pick();
    await save();
    await onEventPage();
    await act(async () => answer(weekly({ cover_url: NEW })));
    expect(await screen.findByText('The photo didn’t upload.', shown)).toBeInTheDocument();
    await waitFor(() => expect(picture(NEW)).toBeInTheDocument());
  });

  it('alone, does not claim that anything is saved yet', async () => {
    setCover.mockReturnValue(new Promise(() => {}));
    await open(weekly({ cover_url: COVER }));
    await pick();
    await save();
    expect(update).not.toHaveBeenCalled();
    const news = await screen.findByText('Adding your photo…', shown);
    await waitFor(() => expect(news).toHaveFocus());
  });

  it('can be taken off, or kept after all', async () => {
    removeCover.mockResolvedValue(weekly());
    await open(weekly({ cover_url: COVER }));
    await press('Remove');
    expect(picture(COVER)).not.toBeInTheDocument();
    await press('Keep the old photo');
    expect(picture(COVER)).toBeInTheDocument();
    await press('Remove');
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave without saving?' })).toBeInTheDocument();
    await press('Keep editing');
    await save();
    expect(removeCover).toHaveBeenCalledWith(SLUG);
    expect(await screen.findByText('Your photo is removed.', shown)).toBeInTheDocument();
    expect(picture(COVER)).not.toBeInTheDocument();
  });

  it('says when it could not be taken off, and tries again', async () => {
    removeCover.mockRejectedValueOnce(offline);
    await open(weekly({ cover_url: COVER }));
    await press('Remove');
    set('Name', 'Riverside Winter Market');
    await save();
    expect(
      await screen.findByText('Your changes are saved, but the photo wasn’t removed.', shown)
    ).toBeInTheDocument();
    expect(picture(COVER)).toBeInTheDocument();
    removeCover.mockResolvedValue(weekly());
    await press('Try again');
    await waitFor(() => expect(picture(COVER)).not.toBeInTheDocument());
    expect(within(document.body).getByText('Your changes are saved.', shown)).toBeInTheDocument();
  });
});

describe('EditEventPage: the forum', () => {
  it('has no say in the event’s thread', async () => {
    await open(weekly());
    expect(screen.getByRole('heading', { name: 'Details' })).toBeInTheDocument();
    expect(screen.queryByRole('heading', { name: 'Forum' })).not.toBeInTheDocument();
    expect(screen.queryByRole('switch', { name: 'Create forum thread' })).not.toBeInTheDocument();
  });
});
