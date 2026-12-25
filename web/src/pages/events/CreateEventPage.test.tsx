import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import CreateEventPage from './CreateEventPage';
import EventForm from '../../components/events/EventForm';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventRequestError, eventsService } from '../../services/eventsService';
import { coverUploads } from '../../utils/eventCover';
import { emptyForm } from '../../utils/eventForm';
import { fetchCategories } from '../../services/forumService';
import type { Category } from '../../types/forum';
import type { EventDetail, EventInput, EventOptions } from '../../types/events';

const auth = vi.hoisted(() => ({ user: { id: 7, username: 'fernkeeper' }, isLoading: false }));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/eventsService', async (orig) => ({
  ...(await orig<typeof import('../../services/eventsService')>()),
  eventsService: { options: vi.fn(), create: vi.fn(), setCover: vi.fn() },
}));
vi.mock('../../services/forumService', () => ({ fetchCategories: vi.fn() }));
vi.mock('../../services/authService', async (orig) => ({
  ...(await orig<typeof import('../../services/authService')>()),
  refreshSession: vi.fn(async () => 'ok' as const),
}));
const forums = vi.mocked(fetchCategories);
const create = vi.mocked(eventsService.create);
const setCover = vi.mocked(eventsService.setCover);
const options = vi.mocked(eventsService.options);

const OPTIONS: EventOptions = {
  can_create: true,
  has_hosted: false,
  categories: [
    { slug: 'farmers-market', name: 'Farmers market' },
    { slug: 'other', name: 'Other' },
  ],
  countries: [
    { code: 'CA', name: 'Canada', regions: [{ code: 'AB', name: 'Alberta' }] },
    {
      code: 'US',
      name: 'United States',
      regions: [
        { code: 'IL', name: 'Illinois' },
        { code: 'MO', name: 'Missouri' },
      ],
    },
  ],
  cities: [],
};
const made = { slug: 'northside-market-a1b2c3', thread_error: null } as EventDetail & {
  thread_error: null;
};
const offline = new EventRequestError('offline', 'Check your connection and try again.');
const photo = new File(['x'], 'market.jpg', { type: 'image/jpeg' });

const LOCAL: Category = {
  id: '1',
  name: 'Local',
  slug: 'local',
  thread_count: 0,
  post_count: 0,
  last_post_at: null,
  forums: [
    ['local-meetups', 'Local meetups'],
    ['plant-swaps', 'Plant swaps'],
  ].map(([slug, name]) => ({
    id: slug,
    slug,
    name,
    created_at: '',
    capabilities: { can_post: true, can_reply: true, can_poll: true, can_attach: true },
  })),
};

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

async function open(list?: string) {
  const page = render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={[{ pathname: '/events/new', state: list ? { list } : null }]}>
        <Routes>
          <Route path="/events/new" element={<CreateEventPage />} />
          <Route path="*" element={<p>Elsewhere</p>} />
        </Routes>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
  await waitFor(() => expect(screen.queryByText('Loading the form')).not.toBeInTheDocument());
  return page;
}

const field = (name: string | RegExp) => screen.getByLabelText<HTMLInputElement>(name);
const set = (name: string | RegExp, value: string) =>
  fireEvent.change(field(name), { target: { value } });
const press = (name: string | RegExp) => userEvent.click(screen.getByRole('button', { name }));
const publish = () => press('Publish event');
const switchOn = (name: string) => userEvent.click(screen.getByRole('switch', { name }));
const pickPhoto = (file = photo) =>
  userEvent.upload(screen.getByTestId('event-photo-input'), file, { applyAccept: false });
/** On the page, not in the live region that repeats it. */
const shown = { ignore: '[data-announcer]' };
const announced = () => document.querySelector('[data-announcer="assertive"]')?.textContent;
const body = (call = 0): EventInput => create.mock.calls[call][0];
const key = (call: number) => create.mock.calls[call][1];

/** Everything a single in-person event needs. */
async function fill() {
  set('Name', 'Northside Winter Market');
  await press('Farmers market');
  set('Starts', '2027-01-09');
  set('Venue', 'Northside Curling Club');
  set('City', 'Calgary');
  set('Country', 'CA');
  set('Province or state', 'AB');
}

beforeEach(() => {
  sessionStorage.clear();
  auth.user = { id: 7, username: 'fernkeeper' };
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Los_Angeles');
  vi.stubGlobal(
    'URL',
    Object.assign(URL, { createObjectURL: () => 'blob:photo', revokeObjectURL: () => {} })
  );
  options.mockResolvedValue(OPTIONS);
  forums.mockReset().mockResolvedValue([LOCAL]);
  create.mockResolvedValue(made);
  setCover.mockResolvedValue(made);
});
afterEach(() => {
  coverUploads.drop(made.slug);
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('CreateEventPage: who may', () => {
  it('explains hosting instead of the form to a member who cannot create', async () => {
    options.mockResolvedValue({ ...OPTIONS, can_create: false });
    await open('?city=x');
    expect(await screen.findByRole('heading', { level: 1 })).toHaveTextContent(/premium/);
    expect(screen.queryByLabelText('Name')).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'See all events' })).toHaveAttribute(
      'href',
      '/events?city=x'
    );
  });

  it('says when the form did not load, which is not the same, and tries again', async () => {
    options.mockRejectedValueOnce(offline);
    await open();
    expect(await screen.findByText('The form didn’t load')).toBeInTheDocument();
    expect(screen.queryByText(/premium/)).not.toBeInTheDocument();
    await press('Try again');
    expect(await screen.findByLabelText('Name')).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('heading', { level: 1 })).toHaveFocus());
  });
});

describe('CreateEventPage: publishing', () => {
  it('publishes and goes to the event, which says so', async () => {
    await open();
    expect(field('Time zone')).toHaveValue('America/Los_Angeles');
    await fill();
    await publish();
    expect(create).toHaveBeenCalledTimes(1);
    expect(body()).toMatchObject({
      title: 'Northside Winter Market',
      category: 'farmers-market',
      timezone: 'America/Los_Angeles',
      start_date: '2027-01-09',
      end_date: '2027-01-09',
      city: 'Calgary',
      region: 'AB',
      country: 'CA',
      repeat: null,
    });
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(screen.getByTestId('state')).toHaveTextContent('{"published":true}');
    expect(setCover).not.toHaveBeenCalled();
  });

  it('passes on the list it was opened from, to go back to', async () => {
    await open('?category=farmers-market');
    await fill();
    await publish();
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(JSON.parse(screen.getByTestId('state').textContent!)).toEqual({
      list: '?category=farmers-market',
      published: true,
    });
  });

  it('a weekly event, with the dates it makes shown first', async () => {
    await open();
    await fill();
    await switchOn('Repeats');
    set('Last date', '2027-05-08');
    expect(screen.getByRole('button', { name: 'Saturday' })).toHaveAttribute(
      'aria-pressed',
      'true'
    );
    expect(screen.getByText(/18 Saturdays, from Jan 9 to May 8\./)).toBeInTheDocument();
    await publish();
    expect(body().repeat).toEqual({ interval: 1, weekdays: [5], until: '2027-05-08' });
  });

  it('keeps what was typed on the other side, and sends the chosen side only', async () => {
    await open();
    await fill();
    await press('Online');
    set('Link to join', 'meet.example.com/a');
    await press('In person');
    expect(field('Venue')).toHaveValue('Northside Curling Club');
    await press('Online');
    expect(field('Link to join')).toHaveValue('meet.example.com/a');
    await publish();
    expect(body()).toMatchObject({
      online_url: 'https://meet.example.com/a',
      venue_name: '',
      city: '',
    });
  });

  it('says the address is public', async () => {
    await open();
    expect(field('Street address')).toHaveAccessibleDescription(
      'This is public. Use a venue address, not your home.'
    );
  });

  it('asks for the region again when the country changes', async () => {
    await open();
    await fill();
    set('Country', 'US');
    expect(field('Province or state')).toHaveValue('');
    await publish();
    expect(create).not.toHaveBeenCalled();
    expect(field('Province or state')).toHaveAccessibleDescription('Pick a province or state.');
  });

  it('a double press sends one request, and the form holds still meanwhile', async () => {
    let answer!: (event: typeof made) => void;
    create.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    await open();
    await fill();
    const button = screen.getByRole('button', { name: 'Publish event' });
    fireEvent.click(button);
    fireEvent.click(button);
    fireEvent.submit(button.closest('form')!);
    expect(create).toHaveBeenCalledTimes(1);
    set('Name', 'Another name');
    expect(field('Name')).toHaveValue('Northside Winter Market');
    await act(async () => answer(made));
    expect(url()).toBe(`/events/${made.slug}`);
  });
});

describe('CreateEventPage: mistakes', () => {
  it('names each one, counts them, and goes to the first', async () => {
    await open();
    expect(announced()).toBe('');
    await publish();
    expect(create).not.toHaveBeenCalled();
    const count = 'Five things need fixing before this can go live.';
    expect(screen.getByText(count, shown)).toBeInTheDocument();
    expect(announced()).toBe(count);
    expect(field('Name')).toHaveFocus();
    expect(field('Name')).toBeInvalid();
    expect(field('Name')).toHaveAccessibleDescription('Give your event a name.');
    expect(screen.getByRole('group', { name: 'Category' })).toHaveAccessibleDescription(
      'Pick a category.'
    );

    set('Name', 'Swap');
    expect(field('Name')).toBeValid();
    expect(screen.getByText(/^Four things need fixing/)).toBeInTheDocument();
    await publish();
    expect(screen.getByRole('button', { name: 'Farmers market' })).toHaveFocus();
  });

  it('shows the server’s own beside the input too, until it changes', async () => {
    create.mockRejectedValue(
      new EventRequestError('refused', 'This is in the past.', {
        status: 400,
        code: 'in_past',
        field: 'end_time',
        fields: { end_time: 'This is in the past.' },
      })
    );
    await open();
    await fill();
    await publish();
    await waitFor(() => expect(field('End time')).toHaveFocus());
    expect(field('End time')).toHaveAccessibleDescription('This is in the past.');
    expect(screen.getByText(/^One thing needs fixing/, shown)).toBeInTheDocument();
    set('Starts', '2027-01-10');
    expect(field('End time')).toBeValid();
  });

  it('an error on an input that is not on the form is still said', async () => {
    create.mockRejectedValue(
      new EventRequestError('refused', 'Invalid input.', {
        status: 400,
        fields: { online_url: 'Check this value.', non_field_errors: 'Send a JSON object.' },
      })
    );
    await open();
    await fill();
    await publish();
    expect(await screen.findByText('Online url: Check this value.')).toBeInTheDocument();
    expect(screen.getByText('Send a JSON object.')).toBeInTheDocument();
  });

  it('tells the daily limit from too many tries', async () => {
    const limited = (code: string) =>
      new EventRequestError('rate_limited', 'Too many requests. Try again later.', {
        status: 429,
        code,
      });
    create
      .mockRejectedValueOnce(limited('daily_limit'))
      .mockRejectedValueOnce(limited('rate_limit_exceeded'));
    await open();
    await fill();
    await publish();
    const form = within(screen.getByRole('button', { name: 'Publish event' }).closest('form')!);
    expect(await form.findByText(/as many events as you can in 24 hours/)).toBeInTheDocument();
    await publish();
    expect(await form.findByText('Too many requests. Try again later.')).toBeInTheDocument();
    expect(form.queryByText(/24 hours/)).not.toBeInTheDocument();
  });
});

describe('CreateEventPage: a lost answer', () => {
  it('the same form again sends the same key, a changed one a new key', async () => {
    create.mockRejectedValue(offline);
    await open();
    await fill();
    await publish();
    const button = screen.getByRole('button', { name: 'Publish event' });
    expect(await screen.findByText(/It may already be live/, shown)).toBeInTheDocument();
    expect(button).toHaveFocus();
    await publish();
    expect(key(1)).toBe(key(0));
    set('Venue', 'Station Hall');
    await publish();
    expect(key(2)).not.toBe(key(0));
  });

  it('the photo goes to the one event that was made', async () => {
    create.mockRejectedValueOnce(offline).mockResolvedValueOnce(made);
    await open();
    await fill();
    await pickPhoto();
    await publish();
    expect(setCover).not.toHaveBeenCalled();
    await publish();
    expect(key(1)).toBe(key(0));
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(setCover).toHaveBeenCalledExactlyOnceWith(made.slug, photo);
  });

  it('a photo that fails keeps the event and the photo', async () => {
    setCover.mockRejectedValue(offline);
    await open();
    await fill();
    await pickPhoto();
    await publish();
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(create).toHaveBeenCalledTimes(1);
    await waitFor(() =>
      expect(coverUploads.get(made.slug)).toMatchObject({ change: photo, error: offline })
    );
  });
});

describe('CreateEventPage: the photo', () => {
  const preview = () => document.querySelector<HTMLImageElement>('img[src="blob:photo"]');

  it('refuses the wrong kind before sending, and keeps the one chosen', async () => {
    await open();
    await pickPhoto(new File(['x'], 'a.pdf', { type: 'application/pdf' }));
    expect(screen.getByText(/Pick a JPEG, PNG, GIF or WebP/, shown)).toBeInTheDocument();
    expect(preview()).toBeNull();
    await pickPhoto();
    expect(preview()).toBeInTheDocument();
    expect(screen.queryByText(/Pick a JPEG/, shown)).not.toBeInTheDocument();
    await pickPhoto(new File(['x'], 'a.pdf', { type: 'application/pdf' }));
    expect(preview()).toBeInTheDocument();
  });

  it('refuses one with too many pixels, or that is not a picture', async () => {
    await open();
    await pickPhoto();
    Object.defineProperties(preview()!, {
      naturalWidth: { value: 8064 },
      naturalHeight: { value: 6048 },
    });
    fireEvent.load(preview()!);
    expect(preview()).toBeNull();
    expect(screen.getByText(/25 megapixels/, shown)).toBeInTheDocument();
    await pickPhoto();
    fireEvent.error(preview()!);
    expect(screen.getByText(/can’t be opened/, shown)).toBeInTheDocument();
  });

  it('can be taken off again', async () => {
    await open();
    await fill();
    await pickPhoto();
    await press('Remove');
    expect(screen.getByRole('button', { name: /Add a photo/ })).toHaveFocus();
    await publish();
    expect(setCover).not.toHaveBeenCalled();
  });
});

describe('CreateEventPage: leaving', () => {
  it('asks first when something would be lost', async () => {
    await open();
    set('Name', 'Swap');
    await press('Sidebar');
    const dialog = screen.getByRole('dialog', { name: 'Leave without publishing?' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Keep editing' }));
    expect(field('Name')).toHaveValue('Swap');
    await press('Sidebar');
    await press('Leave');
    expect(url()).toBe('/forum');
  });

  it('does not ask over an untouched form, and goes back to the same list', async () => {
    await open('?when=past');
    await userEvent.click(screen.getByRole('link', { name: 'Events' }));
    expect(url()).toBe('/events?when=past');
  });
});

describe('CreateEventPage: after an unconfirmed publish', () => {
  it('leaving says that the event may be live', async () => {
    create.mockRejectedValueOnce(offline);
    await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave this page?' })).toHaveTextContent(
      /may already be live/
    );
    expect(screen.queryByText('Leave without publishing?')).not.toBeInTheDocument();
  });

  it('keeps saying so when a later try is turned away before the event is looked for', async () => {
    const limited = new EventRequestError('rate_limited', 'Too many requests.', { status: 429 });
    create.mockRejectedValueOnce(offline).mockRejectedValueOnce(limited);
    await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    await publish();
    await screen.findByText('Too many requests.', shown);
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave this page?' })).toBeInTheDocument();
  });
});

describe('CreateEventPage: the draft', () => {
  it('no longer says it may be live once the same event was refused', async () => {
    const refusal = new EventRequestError('refused', 'No.', {
      status: 400,
      fields: { city: 'No.' },
    });
    create.mockRejectedValueOnce(offline).mockRejectedValueOnce(refusal);
    const first = await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    await publish();
    await waitFor(() => expect(field('City')).toHaveFocus());
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave without publishing?' })).toBeInTheDocument();
    first.unmount();
    await open();
    expect(screen.queryByText(/It may already be live/)).not.toBeInTheDocument();
  });

  it('goes back to the first key when a change tried meanwhile is undone', async () => {
    const limited = new EventRequestError('rate_limited', 'Too many requests.', { status: 429 });
    create.mockRejectedValueOnce(offline).mockRejectedValueOnce(limited);
    await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    set('City', 'Airdrie');
    await publish();
    await screen.findByText('Too many requests.', shown);
    set('City', 'Calgary');
    await publish();
    expect(key(1)).not.toBe(key(0));
    expect(key(2)).toBe(key(0));
  });

  const RESTORED = 'We kept what you filled in.';
  const stored = () => Object.keys(sessionStorage);

  it('is there again after a session that ended', async () => {
    const first = await open();
    await fill();
    await switchOn('Repeats');
    await pickPhoto();
    first.unmount();
    await open();
    expect(screen.getByText(RESTORED)).toBeInTheDocument();
    expect(field('Name')).toHaveValue('Northside Winter Market');
    expect(field('First date')).toHaveValue('2027-01-09');
    expect(field('Province or state')).toHaveValue('AB');
    // A photo cannot be kept, so it says so until there is one again.
    expect(screen.getByText('Your photo has to be picked again.')).toBeInTheDocument();
    await pickPhoto();
    expect(screen.queryByText('Your photo has to be picked again.')).not.toBeInTheDocument();
  });

  it('is not made by opening the page, and goes when the form is empty again', async () => {
    const first = await open();
    expect(stored()).toEqual([]);
    set('Name', 'S');
    expect(stored()).toHaveLength(1);
    set('Name', '');
    expect(stored()).toEqual([]);
    first.unmount();
    await open();
    expect(screen.queryByText(RESTORED)).not.toBeInTheDocument();
  });

  it('asks before a restored form is left, and is not shown to another account', async () => {
    const first = await open();
    await fill();
    first.unmount();
    auth.user = { id: 8, username: 'someone_else' };
    const second = await open();
    expect(field('Name')).toHaveValue('');
    second.unmount();
    auth.user = { id: 7, username: 'fernkeeper' };
    await open();
    await press('Sidebar');
    expect(screen.getByRole('dialog')).toBeInTheDocument();
  });

  it('goes with Leave, and with publishing', async () => {
    const first = await open();
    await fill();
    await press('Sidebar');
    await press('Leave');
    expect(stored()).toEqual([]);
    first.unmount();
    await open();
    await fill();
    await publish();
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(stored()).toEqual([]);
  });

  it('can be started over, once that is confirmed', async () => {
    const first = await open();
    await fill();
    first.unmount();
    await open();
    await press('Start over');
    await press('Keep it');
    expect(field('Name')).toHaveValue('Northside Winter Market');
    await press('Start over');
    const dialog = screen.getByRole('dialog', { name: 'Start over?' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Start over' }));
    expect(field('Name')).toHaveValue('');
    expect(field('Name')).toHaveFocus();
    expect(screen.queryByText(RESTORED)).not.toBeInTheDocument();
    expect(stored()).toEqual([]);
  });

  it('sends the same key after a lost answer, and says what may have happened', async () => {
    create.mockRejectedValueOnce(offline);
    const first = await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    first.unmount();
    await open();
    expect(screen.getByText(/It may already be live/)).toBeInTheDocument();
    await publish();
    expect(key(1)).toBe(key(0));
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
  });

  it('sends the same key when the session ended before any answer', async () => {
    create.mockReturnValueOnce(new Promise(() => {}));
    const first = await open();
    await fill();
    await publish();
    first.unmount();
    await open();
    expect(screen.getByText(/It may already be live/)).toBeInTheDocument();
    await publish();
    expect(key(1)).toBe(key(0));
  });

  it('does not say so while a restored event is being published', async () => {
    const first = await open();
    await fill();
    first.unmount();
    create.mockReturnValueOnce(new Promise(() => {}));
    await open();
    await publish();
    expect(screen.getByRole('button', { name: 'Publishing…' })).toBeInTheDocument();
    expect(screen.getByText(RESTORED)).toBeInTheDocument();
    expect(screen.queryByText(/couldn’t confirm/)).not.toBeInTheDocument();
  });

  it('is gone when the answer comes after the page', async () => {
    let answer!: (event: typeof made) => void;
    create.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    const first = await open();
    await fill();
    await publish();
    first.unmount();
    expect(stored()).toHaveLength(1);
    await act(async () => answer(made));
    expect(stored()).toEqual([]);
  });

  it('is not put back by a failure that comes after it was cleared', async () => {
    let fail!: (error: Error) => void;
    create.mockReturnValue(new Promise((_, reject) => (fail = reject)));
    const first = await open();
    await fill();
    await publish();
    first.unmount();
    sessionStorage.clear(); // a logout
    await act(async () => fail(offline));
    expect(stored()).toEqual([]);
  });

  it('a photo is not sent for an account that has logged out meanwhile', async () => {
    let answer!: (event: typeof made) => void;
    create.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    await open();
    await fill();
    await pickPhoto();
    await publish();
    coverUploads.forget();
    await act(async () => answer(made));
    expect(setCover).not.toHaveBeenCalled();
  });

  it('opens with a first date that has passed, and shows the usual error', async () => {
    const first = await open();
    await fill();
    first.unmount();
    vi.setSystemTime(new Date('2027-02-01T18:00:00Z'));
    create.mockRejectedValue(
      new EventRequestError('refused', 'This is in the past.', {
        status: 400,
        fields: { end_time: 'This is in the past.' },
      })
    );
    await open();
    expect(field('Starts')).toHaveValue('2027-01-09');
    await publish();
    await waitFor(() => expect(field('End time')).toHaveFocus());
    expect(field('End time')).toHaveAccessibleDescription('This is in the past.');
  });

  it('is not kept by a form that did not ask for one, such as an edit', () => {
    render(
      <AnnouncerProvider>
        <MemoryRouter>
          <EventForm
            initial={emptyForm(new Date(), 'America/Los_Angeles')}
            options={OPTIONS}
            submitLabel="Save"
            busyLabel="Saving…"
            onSubmit={vi.fn()}
            errorText={() => ''}
          />
        </MemoryRouter>
      </AnnouncerProvider>
    );
    set('Name', 'Swap');
    expect(stored()).toEqual([]);
  });
});

describe('CreateEventPage: the forum thread', () => {
  const THREAD = 'Create forum thread';
  const thread = () => screen.getByRole('switch', { name: THREAD });
  const picker = () => screen.getByRole<HTMLSelectElement>('combobox', { name: 'Forum' });
  const pick = async (slug: string) => {
    await waitFor(() => expect(picker()).toBeEnabled());
    await userEvent.selectOptions(picker(), slug);
  };
  const sentForum = (call = 0) => create.mock.calls[call][2];
  const refusal = "You can't post in that forum. Pick another.";
  const refusedForum = new EventRequestError('refused', `forum: ${refusal}`, {
    status: 400,
    code: 'invalid',
    fields: { forum: refusal },
  });

  it('is off at first: no forums are asked for and none is sent', async () => {
    await open();
    expect(screen.getByRole('heading', { name: 'Forum' })).toBeInTheDocument();
    expect(thread()).not.toBeChecked();
    expect(thread()).toHaveAccessibleDescription(
      'A place to talk about the event. It shows the event with its reply buttons.'
    );
    expect(screen.queryByRole('combobox', { name: 'Forum' })).not.toBeInTheDocument();
    expect(screen.queryByText(/The thread opens with/)).not.toBeInTheDocument();
    await fill();
    await publish();
    expect(forums).not.toHaveBeenCalled();
    expect(create).toHaveBeenCalledTimes(1);
    expect(sentForum()).toBeUndefined();
  });

  it('on, it sends the forum picked, apart from the event', async () => {
    await open();
    await fill();
    await switchOn(THREAD);
    expect(
      screen.getByText('The thread opens with your event’s name and description.')
    ).toBeInTheDocument();
    await pick('local-meetups');
    await publish();
    expect(sentForum()).toBe('local-meetups');
    expect(body()).not.toHaveProperty('forum');
    expect(body()).not.toHaveProperty('thread');
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(screen.getByTestId('state')).toHaveTextContent('{"published":true}');
  });

  it('on without a forum, it is one more thing to fix', async () => {
    await open();
    await switchOn(THREAD);
    await waitFor(() => expect(picker()).toBeEnabled());
    await publish();
    expect(create).not.toHaveBeenCalled();
    expect(screen.getByText(/^Six things need fixing/, shown)).toBeInTheDocument();
    await fill();
    await publish();
    expect(create).not.toHaveBeenCalled();
    expect(picker()).toHaveFocus();
    expect(picker()).toBeInvalid();
    expect(picker()).toHaveAccessibleDescription('Pick a forum for the thread.');
    await pick('plant-swaps');
    expect(picker()).toBeValid();
    expect(screen.queryByText(/fixing/, shown)).not.toBeInTheDocument();
  });

  it('goes to the count when the picker cannot take the focus', async () => {
    forums.mockResolvedValue([]);
    await open();
    await fill();
    await switchOn(THREAD);
    await screen.findByText('There’s no forum you can post in.');
    await publish();
    expect(screen.getByText(/^One thing needs fixing/, shown).parentElement).toHaveFocus();
  });

  it('turned off, it takes its error with it, sends no forum and remembers the pick', async () => {
    await open();
    await fill();
    await switchOn(THREAD);
    await publish();
    expect(picker()).toBeInvalid();
    await userEvent.click(thread());
    expect(screen.queryByText(/fixing/, shown)).not.toBeInTheDocument();
    await userEvent.click(thread());
    await waitFor(() => expect(picker()).toBeEnabled());
    expect(picker()).toBeValid();
    await pick('plant-swaps');
    await userEvent.click(thread());
    await userEvent.click(thread());
    await waitFor(() => expect(picker()).toHaveValue('plant-swaps'));
    await userEvent.click(thread());
    await publish();
    expect(sentForum()).toBeUndefined();
  });

  it('a refusal from the server lands on the picker, until another is picked', async () => {
    create.mockRejectedValueOnce(refusedForum);
    await open();
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    await publish();
    await waitFor(() => expect(picker()).toHaveFocus());
    expect(picker()).toHaveAccessibleDescription(refusal);
    expect(screen.queryByText(/forum: /i, shown)).not.toBeInTheDocument();
    await pick('plant-swaps');
    expect(screen.queryByText(refusal)).not.toBeInTheDocument();
    expect(screen.queryByText(/fixing/, shown)).not.toBeInTheDocument();
    await publish();
    expect(sentForum(1)).toBe('plant-swaps');
  });

  it('turning the thread off takes a refusal from the server with it', async () => {
    create.mockRejectedValueOnce(refusedForum);
    await open();
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    await publish();
    await screen.findByText(refusal);
    await userEvent.click(thread());
    expect(screen.queryByText(refusal)).not.toBeInTheDocument();
    expect(screen.queryByText(/fixing/, shown)).not.toBeInTheDocument();
  });

  it('another forum, or none, after a lost answer keeps the key', async () => {
    create.mockRejectedValue(offline);
    await open();
    await fill();
    await publish();
    await screen.findByText(/It may already be live/, shown);
    await switchOn(THREAD);
    await pick('local-meetups');
    await publish();
    await pick('plant-swaps');
    await publish();
    await userEvent.click(thread());
    await publish();
    expect(create.mock.calls.map(([, , forum]) => forum)).toEqual([
      undefined,
      'local-meetups',
      'plant-swaps',
      undefined,
    ]);
    expect(new Set(create.mock.calls.map(([, sent]) => sent)).size).toBe(1);
  });

  it('a forum refused after a lost answer does not settle it: the event may still be live', async () => {
    create.mockRejectedValueOnce(offline).mockRejectedValueOnce(refusedForum);
    const first = await open();
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    await publish();
    await screen.findByText(/It may already be live/, shown);
    await publish();
    await screen.findByText(refusal);
    first.unmount();
    await open();
    expect(screen.getByText(/It may already be live/)).toBeInTheDocument();
    await pick('plant-swaps');
    await publish();
    expect(sentForum(2)).toBe('plant-swaps');
    expect(key(2)).toBe(key(0));
  });

  it('passes on why there is no thread, with the forum, for the event’s page', async () => {
    const thread_error = {
      code: 'failed' as const,
      message: 'The forum thread couldn’t be started.',
    };
    create.mockResolvedValue({ ...made, thread_error });
    await open('?when=past');
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    await publish();
    await waitFor(() => expect(url()).toBe(`/events/${made.slug}`));
    expect(JSON.parse(screen.getByTestId('state').textContent!)).toEqual({
      list: '?when=past',
      published: true,
      thread: { error: thread_error, forum: 'local-meetups' },
    });
  });

  it('counts as unsaved work, and is in the draft', async () => {
    const first = await open();
    await switchOn(THREAD);
    await pick('local-meetups');
    await press('Sidebar');
    expect(screen.getByRole('dialog', { name: 'Leave without publishing?' })).toBeInTheDocument();
    first.unmount();
    await open();
    expect(thread()).toBeChecked();
    await waitFor(() => expect(picker()).toHaveValue('local-meetups'));
  });

  it('a drafted forum that has closed since has to be picked again', async () => {
    const first = await open();
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    first.unmount();
    forums.mockResolvedValue([{ ...LOCAL, forums: LOCAL.forums.slice(1) }]);
    await open();
    await waitFor(() => expect(picker()).toBeEnabled());
    await publish();
    expect(create).not.toHaveBeenCalled();
    expect(picker()).toHaveAccessibleDescription('Pick a forum for the thread.');
  });

  it('a drafted forum is seen to be held, and is sent, when the list does not load', async () => {
    const first = await open();
    await fill();
    await switchOn(THREAD);
    await pick('local-meetups');
    first.unmount();
    forums.mockRejectedValue(new Error('offline'));
    await open();
    await screen.findByText('The forums didn’t load.');
    expect(picker()).toHaveDisplayValue('The forum you picked');
    await publish();
    expect(sentForum()).toBe('local-meetups');
  });
});
