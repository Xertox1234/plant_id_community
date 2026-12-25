/** The host's own event, on its page and in the panel: the bar, and editing one date. */
import type { ReactElement } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import EditEventPage from './EditEventPage';
import EventPage from './EventPage';
import EventsPage from './EventsPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import type { DateCard, EventDateRow, EventDetail } from '../../types/events';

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
      list: vi.fn(),
      options: vi.fn(),
      get: vi.fn(),
      update: vi.fn(),
      updateDate: vi.fn(),
      attendees: vi.fn(),
      calendarUrl: actual.eventsService.calendarUrl,
    },
  };
});
const service = vi.mocked(eventsService);
const { updateDate } = service;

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
const DEC19 = date('2026-12-19');
const DEC26 = date('2026-12-26', { note: 'Indoors today' });
const JAN2 = date('2027-01-02');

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
  description: '',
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
  past_dates: [DEC19],
  discussion: null,
  ...over,
});
const only = (row: EventDateRow, over: Partial<EventDetail> = {}) =>
  weekly({ next_date: row, upcoming_dates: [row], upcoming_dates_count: 1, ...over });
const refused = (code: string, message: string, field: string) =>
  new EventRequestError('refused', message, {
    status: 409,
    code,
    field,
    fields: { [field]: message },
  });

function Location() {
  const { pathname, search, state } = useLocation();
  return (
    <>
      <output data-testid="location">{pathname + search}</output>
      <output data-testid="state">{JSON.stringify(state)}</output>
    </>
  );
}
const url = () => screen.getByTestId('location').textContent;
const state = () => JSON.parse(screen.getByTestId('state').textContent || 'null');

function show(
  event: EventDetail,
  entry: string | object = `/events/${SLUG}`,
  form = <p>The form</p>
) {
  service.get.mockResolvedValue(event);
  render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={[entry]}>
        <Routes>
          <Route path="/events/:slug/edit" element={form} />
          <Route path="/events" element={<EventsPage />}>
            <Route path=":slug" element={<EventPage />} />
          </Route>
        </Routes>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
}
const button = (name: string | RegExp) => screen.getByRole('button', { name });
const press = (name: string | RegExp) => userEvent.click(button(name));
const set = (name: string | RegExp, value: string) =>
  fireEvent.change(screen.getByLabelText(name), { target: { value } });
const shown = { ignore: '[data-announcer]' };
const CHOICE = 'What do you want to change?';
/** From the event to the dialog for the date it shows. */
const editDate = async (day = 'Sat, Dec 26') => {
  await userEvent.click(await screen.findByRole('button', { name: 'Edit' }));
  await press('Continue');
  return screen.getByRole('dialog', { name: `Edit ${day}` });
};

const originalMatchMedia = window.matchMedia;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = { id: 7, username: 'riverside_market' };
  service.attendees.mockResolvedValue({ results: [], next: null });
  updateDate.mockReset();
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
});
afterEach(() => {
  window.matchMedia = originalMatchMedia;
  vi.restoreAllMocks();
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe('The host bar', () => {
  it('is the host’s', async () => {
    show(weekly());
    expect(await screen.findByText('You’re hosting this event')).toBeInTheDocument();
  });

  it('says something else to staff, for an event with no host too', async () => {
    auth.user = { id: 1, username: 'moderator' };
    show(weekly({ host: { username: '[deleted]', display_name: 'Deleted', avatar_url: null } }));
    expect(await screen.findByText('You can manage this event')).toBeInTheDocument();
    expect(button('Edit')).toBeInTheDocument();
  });

  it('is not there for anyone else', async () => {
    auth.user = { id: 2, username: 'fernkeeper' };
    show(weekly({ can_edit: false }));
    await screen.findByRole('heading', { level: 1 });
    expect(screen.queryByText(/hosting this event|manage this event/)).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit' })).not.toBeInTheDocument();
  });

  it('a single event goes straight to the form, with the way back', async () => {
    show(only(DEC26, { repeat: null, past_dates: [] }), {
      pathname: `/events/${SLUG}`,
      state: { list: '?city=x' },
    });
    await userEvent.click(await screen.findByRole('link', { name: 'Edit' }));
    expect(url()).toBe(`/events/${SLUG}/edit`);
    expect(state()).toEqual({ list: '?city=x' });
  });

  it('a repeating one asks which dates', async () => {
    show(weekly());
    await userEvent.click(await screen.findByRole('button', { name: 'Edit' }));
    const dialog = screen.getByRole('dialog', { name: CHOICE });
    expect(within(dialog).getByRole('radio', { name: /Only Sat, Dec 26/ })).toBeChecked();
    await userEvent.click(within(dialog).getByRole('radio', { name: /All upcoming dates/ }));
    await press('Continue');
    expect(url()).toBe(`/events/${SLUG}/edit`);
  });

  it('does not offer a date that is over', async () => {
    show(weekly(), `/events/${SLUG}?date=2026-12-19`);
    expect(await screen.findByRole('link', { name: 'Edit' })).toHaveAttribute(
      'href',
      `/events/${SLUG}/edit?date=2026-12-19`
    );
  });

  it('tells the host of a cancelled event that it can still be edited', async () => {
    const off = { ...DEC26, cancelled: true };
    show(weekly({ status: 'cancelled', next_date: null, upcoming_dates: [off] }));
    expect(await screen.findByText(/You can still edit the page/)).toBeInTheDocument();
    await press('Edit');
    expect(screen.getByRole('radio', { name: /The whole event/ })).toBeInTheDocument();
  });
});

describe('Editing one date', () => {
  it('sends what changed and shows it', async () => {
    show(weekly());
    const dialog = await editDate();
    expect(within(dialog).getByLabelText('Starts')).toHaveValue('09:00');
    expect(within(dialog).getByLabelText('Note for this date')).toHaveValue('Indoors today');
    expect(dialog).toHaveTextContent('If you change the time, anyone attending this date is told.');
    set('Starts', '10:00');
    updateDate.mockResolvedValue({
      ...DEC26,
      starts_at: '2026-12-26T16:00:00Z',
      local_start: '2026-12-26T10:00',
    });
    await press('Save');
    expect(updateDate).toHaveBeenCalledWith(SLUG, '2026-12-26', { start_time: '10:00' });
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(screen.getByText('10:00 AM to 3:00 PM')).toBeInTheDocument();
    expect(screen.getByText('Your changes to Sat, Dec 26 are saved.', shown)).toBeInTheDocument();
    expect(button('Edit')).toHaveFocus();
  });

  it('with nothing changed sends nothing and claims nothing', async () => {
    show(weekly());
    await editDate();
    await press('Save');
    expect(updateDate).not.toHaveBeenCalled();
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(screen.queryByText(/are saved/)).not.toBeInTheDocument();
  });

  it('an emptied note is cleared', async () => {
    show(weekly());
    await editDate();
    set('Note for this date', ' ');
    updateDate.mockResolvedValue({ ...DEC26, note: '' });
    await press('Save');
    expect(updateDate).toHaveBeenCalledWith(SLUG, '2026-12-26', { note: '' });
    await waitFor(() => expect(screen.queryByText(/From the host/)).not.toBeInTheDocument());
  });

  it.each<[string, EventDateRow, Partial<EventDetail>]>([
    ['an all-day event', DEC26, { all_day: true }],
    ['a cancelled date', { ...DEC26, cancelled: true }, {}],
    ['a cancelled event', DEC26, { status: 'cancelled' }],
    ['a date under way', { ...DEC26, starts_at: '2026-12-24T17:00:00Z' }, {}],
  ])('only the note for %s', async (_name, row, over) => {
    show(only(row, over));
    const dialog = await editDate();
    expect(within(dialog).queryByLabelText('Starts')).not.toBeInTheDocument();
    expect(dialog).not.toHaveTextContent('If you change the time');
    expect(within(dialog).getByLabelText('Note for this date')).toBeInTheDocument();
  });

  it('refuses an end that is now before the start, and says when it is the next day', async () => {
    show(weekly());
    const dialog = await editDate();
    set('Starts', '16:00');
    await press('Save');
    expect(updateDate).not.toHaveBeenCalled();
    expect(screen.getByText('The end is before the start.', shown)).toBeInTheDocument();
    expect(screen.getByLabelText('Starts')).toHaveFocus();
    // Both changed: a night.
    set('Starts', '20:00');
    set('Ends', '02:00');
    expect(dialog).toHaveTextContent('Ends on Sun, Dec 27.');
  });

  it('sends a value again that was put back after a save with no answer', async () => {
    show(weekly());
    await editDate();
    updateDate.mockRejectedValueOnce(new EventRequestError('offline', 'x'));
    set('Starts', '10:00');
    await press('Save');
    await waitFor(() => expect(updateDate).toHaveBeenCalledTimes(1));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled());
    set('Starts', '09:00');
    await press('Save');
    expect(updateDate).toHaveBeenLastCalledWith(SLUG, '2026-12-26', { start_time: '09:00' });
  });

  const TEN = {
    ...DEC26,
    starts_at: '2026-12-26T16:00:00Z',
    local_start: '2026-12-26T10:00',
  };
  const loseAnswer = async () => {
    updateDate.mockRejectedValueOnce(new EventRequestError('offline', 'x'));
    set('Starts', '10:00');
    await press('Save');
    await screen.findByText(/couldn’t confirm/, shown);
  };

  it('closed after a save with no answer, shows the date as the server has it', async () => {
    show(weekly());
    await editDate();
    await loseAnswer();
    service.get.mockResolvedValue(weekly({ next_date: TEN, upcoming_dates: [TEN, JAN2] }));
    await press('Back');
    expect(await screen.findByText('10:00 AM to 3:00 PM')).toBeInTheDocument();
    await editDate();
    expect(screen.getByLabelText('Starts')).toHaveValue('10:00');
    // Known by now, so there is nothing left to send.
    await press('Save');
    expect(updateDate).toHaveBeenCalledTimes(1);
  });

  it('with no answer to that either, keeps what was sent for the next opening', async () => {
    show(weekly());
    await editDate();
    await loseAnswer();
    service.get.mockRejectedValue(new EventRequestError('offline', 'x'));
    await userEvent.keyboard('{Escape}');
    await editDate();
    expect(screen.getByLabelText('Starts')).toHaveValue('10:00');
    set('Starts', '09:00');
    updateDate.mockResolvedValue(DEC26);
    await press('Save');
    expect(updateDate).toHaveBeenLastCalledWith(SLUG, '2026-12-26', { start_time: '09:00' });
    // Answered: the next opening starts from the date as it is.
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    await editDate();
    await press('Save');
    expect(updateDate).toHaveBeenCalledTimes(2);
  });

  it('names the day of an online event as the page does, for a viewer elsewhere', async () => {
    // Its morning is the next day there, whatever the time of year.
    vi.stubEnv('TZ', 'Pacific/Kiritimati');
    show(only(DEC26, { is_online: true }));
    expect(await screen.findByText('Sunday, December 27')).toBeInTheDocument();
    await press('Edit');
    expect(screen.getByRole('radio', { name: /^Only Sun, Dec 27/ })).toBeInTheDocument();
    await press('Continue');
    set('Note for this date', 'Bring a cutting');
    updateDate.mockResolvedValue({ ...DEC26, note: 'Bring a cutting' });
    await press('Save');
    expect(
      await screen.findByText('Your changes to Sun, Dec 27 are saved.', shown)
    ).toBeInTheDocument();
  });

  it('says whose time it is where the viewer reads another', async () => {
    vi.stubEnv('TZ', 'America/Los_Angeles');
    show(weekly());
    expect(await editDate()).toHaveTextContent('Times are Edmonton, Calgary (Mountain Time).');
  });

  it('keeps the note when a date has started meanwhile, and says so', async () => {
    updateDate.mockRejectedValueOnce(
      refused('already_started', 'This has already started.', 'start_time')
    );
    show(weekly());
    const dialog = await editDate();
    set('Starts', '10:00');
    set('Note for this date', 'Back hall');
    await press('Save');
    expect(await within(dialog).findByText('This has already started.')).toBeInTheDocument();
    expect(within(dialog).queryByLabelText('Starts')).not.toBeInTheDocument();
    updateDate.mockResolvedValue({ ...DEC26, note: 'Back hall' });
    await press('Save');
    expect(updateDate).toHaveBeenLastCalledWith(SLUG, '2026-12-26', { note: 'Back hall' });
  });

  it('a lost answer claims nothing, and the note is still there', async () => {
    updateDate.mockRejectedValueOnce(new EventRequestError('offline', 'x'));
    show(weekly());
    const dialog = await editDate();
    set('Note for this date', 'Back hall');
    await press('Save');
    expect(await within(dialog).findByText(/couldn’t confirm/)).toBeInTheDocument();
    expect(within(dialog).getByLabelText('Note for this date')).toHaveValue('Back hall');
  });

  it('says when the date is no longer there', async () => {
    updateDate.mockRejectedValueOnce(new EventGone());
    show(weekly());
    await editDate();
    set('Note for this date', 'Back hall');
    service.get.mockResolvedValue(only(JAN2));
    await press('Save');
    expect(
      await screen.findByText('That date was taken off, so nothing was saved.', shown)
    ).toBeInTheDocument();
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('says when the whole event is no longer there', async () => {
    updateDate.mockRejectedValueOnce(new EventGone());
    show(weekly());
    await editDate();
    set('Note for this date', 'Back hall');
    service.get.mockRejectedValue(new EventGone());
    await press('Save');
    expect(await screen.findByText('This event isn’t available')).toBeInTheDocument();
  });
});

describe('In the panel', () => {
  const { slug, title, category, host } = weekly();
  const summary = { ...weekly(), slug, title, category, host };
  const rows: DateCard[] = [
    { ...DEC26, event: summary },
    {
      ...date('2026-12-26'),
      uuid: 'swap',
      starts_at: '2026-12-26T18:00:00Z',
      event: { ...summary, slug: 'swap', title: 'Cutting swap' },
    },
  ];
  const open = async (form?: ReactElement) => {
    window.matchMedia = (query: string) =>
      ({ ...originalMatchMedia(query), matches: query.includes('1024') }) as MediaQueryList;
    service.options.mockResolvedValue({
      can_create: true,
      has_hosted: true,
      categories: [],
      countries: [],
      cities: [],
    });
    service.list.mockResolvedValue({ results: rows, next: null });
    show(weekly(), '/events', form);
    await waitFor(() => expect(document.getElementById(`event-date-${DEC26.uuid}`)).toBeVisible());
    await userEvent.click(document.getElementById(`event-date-${DEC26.uuid}`)!);
    return screen.findByRole('dialog', { name: title });
  };

  it('one Escape closes only the dialog on top, and focus goes back to Edit', async () => {
    const panel = await open();
    await userEvent.click(await within(panel).findByRole('button', { name: 'Edit' }));
    expect(screen.getByRole('dialog', { name: CHOICE })).toBeInTheDocument();
    await press('Continue');
    expect(screen.queryByRole('dialog', { name: CHOICE })).not.toBeInTheDocument();
    await userEvent.keyboard('{Escape}');
    expect(screen.queryByRole('dialog', { name: /^Edit Sat/ })).not.toBeInTheDocument();
    expect(screen.getByRole('dialog', { name: title })).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Edit' })).toHaveFocus();
  });

  it('the card behind it shows the new time and note, in its new place', async () => {
    await open();
    await editDate();
    set('Starts', '13:00');
    set('Note for this date', 'Back hall');
    updateDate.mockResolvedValue({
      ...DEC26,
      note: 'Back hall',
      starts_at: '2026-12-26T20:00:00Z',
      local_start: '2026-12-26T13:00',
    });
    await press('Save');
    const card = document.getElementById(`event-date-${DEC26.uuid}`)!;
    await waitFor(() => expect(card).toHaveTextContent('1:00 PM · Back hall'));
    const links = [...document.querySelectorAll('[id^="event-date-"]')].map((a) => a.id);
    expect(links).toEqual(['event-date-swap', `event-date-${DEC26.uuid}`]);
  });

  const card = () => document.getElementById(`event-date-${DEC26.uuid}`)!;
  const TEN = { ...DEC26, starts_at: '2026-12-26T16:00:00Z', local_start: '2026-12-26T10:00' };

  it('the card behind it hears what became of a save with no answer', async () => {
    await open();
    await editDate();
    updateDate.mockRejectedValueOnce(new EventRequestError('offline', 'x'));
    set('Starts', '10:00');
    await press('Save');
    await screen.findByText(/couldn’t confirm/, shown);
    service.get.mockResolvedValue(weekly({ next_date: TEN, upcoming_dates: [TEN, JAN2] }));
    await press('Back');
    await waitFor(() => expect(card()).toHaveTextContent('10:00 AM'));
  });

  it('and what a refusal found out about the date', async () => {
    await open();
    await editDate();
    updateDate.mockRejectedValueOnce(
      refused('already_started', 'This has already started.', 'start_time')
    );
    set('Starts', '13:00');
    service.get.mockResolvedValue(weekly({ next_date: TEN, upcoming_dates: [TEN, JAN2] }));
    await press('Save');
    await waitFor(() => expect(card()).toHaveTextContent('10:00 AM'));
  });

  it('and that the whole event was cancelled', async () => {
    await open();
    await editDate();
    updateDate.mockRejectedValueOnce(
      refused('date_cancelled', 'This date is cancelled.', 'start_time')
    );
    set('Starts', '13:00');
    const off = { ...DEC26, cancelled: true };
    service.get.mockResolvedValue(
      weekly({ status: 'cancelled', next_date: null, upcoming_dates: [off] })
    );
    await press('Save');
    await waitFor(() => expect(card()).not.toBeInTheDocument());
  });

  it('comes back from the form with the news in focus and a fresh card behind', async () => {
    const panel = await open(<EditEventPage />);
    await userEvent.click(await within(panel).findByRole('button', { name: 'Edit' }));
    await userEvent.click(screen.getByRole('radio', { name: /All upcoming dates/ }));
    await press('Continue');
    fireEvent.change(await screen.findByLabelText('Name'), {
      target: { value: 'Riverside Winter Market' },
    });
    const now = weekly({ title: 'Riverside Winter Market' });
    service.update.mockResolvedValue(now);
    service.get.mockResolvedValue(now);
    service.list.mockResolvedValue({
      results: [{ ...rows[0], event: { ...summary, title: now.title } }, rows[1]],
      next: null,
    });
    await press('Save changes');
    const back = await screen.findByRole('dialog', { name: 'Riverside Winter Market' });
    const news = await within(back).findByText('Your changes are saved.');
    await waitFor(() => expect(news).toHaveFocus());
    expect(url()).toBe(`/events/${SLUG}?date=${DEC26.uuid}`);
    await waitFor(() => expect(card()).toHaveTextContent('Riverside Winter Market'));
    await userEvent.keyboard('{Escape}');
    await waitFor(() => expect(url()).toBe('/events'));
    expect(card()).toHaveFocus();
  });

  it('the form is told that it was opened from the panel', async () => {
    await open();
    await press('Edit');
    await userEvent.click(screen.getByRole('radio', { name: /All upcoming dates/ }));
    await press('Continue');
    expect(url()).toBe(`/events/${SLUG}/edit?date=${DEC26.uuid}`);
    expect(state()).toEqual({ panel: true, list: '' });
  });
});
