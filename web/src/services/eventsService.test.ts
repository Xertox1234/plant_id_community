import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { AxiosError } from 'axios';
import { API_ORIGIN } from '@/config/api';
import { getCsrfToken } from '../utils/csrf';
import {
  fullUrl,
  httpError,
  installAdapter,
  ok,
  restoreAdapter,
  type AdapterMock,
} from '../tests/apiClientHarness';
import { EventGone, EventRequestError, eventsService } from './eventsService';
import type { EventInput } from '../types/events';

vi.mock('../utils/csrf', () => ({
  getCsrfToken: vi.fn(),
  clearCsrfToken: vi.fn(),
}));
vi.mock('../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

const SLUG = 'riverside-market-a1b2c3';
const DATE = '11111111-1111-1111-1111-111111111111';
const BASE = `${API_ORIGIN}/api/v1/events/`;
const DATE_URL = `${BASE}${SLUG}/dates/${DATE}/`;
const PAGE = { results: [], next: null, previous: null };

describe('eventsService', () => {
  let adapter: AdapterMock;

  beforeEach(() => {
    vi.mocked(getCsrfToken).mockResolvedValue('csrf-123');
    adapter = installAdapter();
  });
  afterEach(() => {
    restoreAdapter();
  });

  const answer = (data: unknown, status = 200) =>
    adapter.mockImplementation(async (config) => ok(config, data, status));
  const fail = (status: number, data: unknown = {}) =>
    adapter.mockImplementation(async (config) => {
      throw httpError(config, status, data);
    });
  const sent = () => {
    const config = adapter.mock.calls[0][0];
    return {
      method: config.method,
      url: fullUrl(config),
      body: config.data === undefined ? undefined : JSON.parse(config.data),
      csrf: config.headers.get('X-CSRFToken'),
    };
  };
  const errorFrom = (request: Promise<unknown>) =>
    request.then(
      () => expect.fail('expected a rejection'),
      (error: unknown) => error
    );

  describe('requests', () => {
    it('options', async () => {
      answer({ can_create: false });
      await expect(eventsService.options()).resolves.toEqual({ can_create: false });
      expect(sent()).toMatchObject({ method: 'get', url: `${BASE}options/` });
    });

    it('list sends the chosen filters, the city by its key', async () => {
      answer(PAGE);
      await eventsService.list({
        when: 'past',
        category: 'market',
        city: 'US|IL|springfield',
        mine: 'attending',
      });
      const url = new URL(sent().url);
      expect(url.origin + url.pathname).toBe(BASE);
      expect(Object.fromEntries(url.searchParams)).toEqual({
        when: 'past',
        category: 'market',
        city: 'US|IL|springfield',
        mine: 'attending',
      });
    });

    it('list leaves out filters that are not set', async () => {
      answer(PAGE);
      await eventsService.list({ when: 'upcoming' });
      expect(sent().url).toBe(`${BASE}?when=upcoming`);
    });

    it("datesOf lists one event's upcoming dates", async () => {
      answer(PAGE);
      await eventsService.datesOf(SLUG);
      expect(sent().url).toBe(`${BASE}?when=upcoming&event=${SLUG}`);
    });

    it('get', async () => {
      answer({ slug: SLUG });
      await expect(eventsService.get(SLUG)).resolves.toEqual({ slug: SLUG });
      expect(sent()).toMatchObject({ method: 'get', url: `${BASE}${SLUG}/` });
    });

    it('a slug from the address bar cannot reach another route', async () => {
      answer({});
      await eventsService.get('a/report?x');
      expect(sent().url).toBe(`${BASE}a%2Freport%3Fx/`);
    });

    it('reply PUTs the status', async () => {
      answer({ attending_count: 4, my_reply: 'attending' });
      await expect(eventsService.reply(SLUG, DATE, 'attending')).resolves.toEqual({
        attending_count: 4,
        my_reply: 'attending',
      });
      expect(sent()).toEqual({
        method: 'put',
        url: `${DATE_URL}attendance/`,
        body: { status: 'attending' },
        csrf: 'csrf-123',
      });
    });

    it('reply(null) DELETEs, with no body', async () => {
      answer({ attending_count: 3, my_reply: null });
      await expect(eventsService.reply(SLUG, DATE, null)).resolves.toEqual({
        attending_count: 3,
        my_reply: null,
      });
      expect(sent()).toEqual({
        method: 'delete',
        url: `${DATE_URL}attendance/`,
        body: undefined,
        csrf: 'csrf-123',
      });
    });

    it('attendees', async () => {
      answer(PAGE);
      await eventsService.attendees(SLUG, DATE);
      expect(sent()).toMatchObject({ method: 'get', url: `${DATE_URL}attendees/` });
    });

    it('report POSTs the reason and detail', async () => {
      answer({ reported: true }, 201);
      await expect(eventsService.report(SLUG, 'wrong_info', 'Closed')).resolves.toBeUndefined();
      expect(sent()).toMatchObject({
        method: 'post',
        url: `${BASE}${SLUG}/report/`,
        body: { reason: 'wrong_info', detail: 'Closed' },
      });
    });

    it('create POSTs the event with its key', async () => {
      answer({ slug: SLUG }, 201);
      const body = { title: 'Swap' } as EventInput;
      await expect(eventsService.create(body, 'key-1')).resolves.toEqual({ slug: SLUG });
      expect(sent()).toMatchObject({ method: 'post', url: BASE, body, csrf: 'csrf-123' });
      expect(adapter.mock.calls[0][0].headers.get('Idempotency-Key')).toBe('key-1');
    });

    it('create sends the forum to start a thread in, and gives why one was not', async () => {
      const thread_error = {
        code: 'rate_limited',
        message: "You've started too many forum threads. Try again later.",
      };
      // The event was made: a refused thread is part of a success.
      answer({ slug: SLUG, discussion: { state: 'available' }, thread_error }, 201);
      const body = { title: 'Swap' } as EventInput;
      await expect(eventsService.create(body, 'key-1', 'local-meetups')).resolves.toMatchObject({
        slug: SLUG,
        thread_error,
      });
      expect(sent().body).toEqual({ title: 'Swap', forum: 'local-meetups' });
      expect(adapter.mock.calls[0][0].headers.get('Idempotency-Key')).toBe('key-1');
    });

    it.each([undefined, ''])('create leaves `forum` out when it is %j', async (forum) => {
      answer({ slug: SLUG }, 201);
      await eventsService.create({ title: 'Swap' } as EventInput, 'key-1', forum);
      expect(sent().body).toEqual({ title: 'Swap' });
    });

    it('startThread POSTs the forum, and gives the event as it then is', async () => {
      const discussion = { state: 'pending' };
      answer({ slug: SLUG, discussion }, 201);
      await expect(eventsService.startThread(SLUG, 'local-meetups')).resolves.toEqual({
        slug: SLUG,
        discussion,
      });
      expect(sent()).toEqual({
        method: 'post',
        url: `${BASE}${SLUG}/thread/`,
        body: { forum: 'local-meetups' },
        csrf: 'csrf-123',
      });
    });

    it('setCover PUTs the file as multipart, with time for a slow connection', async () => {
      answer({ slug: SLUG });
      const file = new File(['x'], 'market.jpg', { type: 'image/jpeg' });
      await eventsService.setCover(SLUG, file);
      const config = adapter.mock.calls[0][0];
      expect(config.method).toBe('put');
      expect(fullUrl(config)).toBe(`${BASE}${SLUG}/cover/`);
      expect((config.data as FormData).get('image')).toBe(file);
      expect(String(config.headers.get('Content-Type'))).not.toContain('json');
      expect(config.timeout).toBeGreaterThan(30000);
    });

    it('update PATCHes what changed', async () => {
      answer({ slug: SLUG });
      await expect(eventsService.update(SLUG, { title: 'Swap' })).resolves.toEqual({ slug: SLUG });
      expect(sent()).toMatchObject({
        method: 'patch',
        url: `${BASE}${SLUG}/`,
        body: { title: 'Swap' },
      });
    });

    it('updateDate PATCHes one date', async () => {
      answer({ uuid: 'd1', note: 'Indoors' });
      await eventsService.updateDate(SLUG, 'd1', { note: 'Indoors' });
      expect(sent()).toMatchObject({
        method: 'patch',
        url: `${BASE}${SLUG}/dates/d1/`,
        body: { note: 'Indoors' },
      });
    });

    it.each([
      ['cancel', () => eventsService.cancel(SLUG), 'cancel/'],
      ['cancelDate', () => eventsService.cancelDate(SLUG, 'd1'), 'dates/d1/cancel/'],
      ['restore', () => eventsService.restore(SLUG), 'restore/'],
      ['restoreDate', () => eventsService.restoreDate(SLUG, 'd1'), 'dates/d1/restore/'],
    ])('%s POSTs, and gives the event as it then is', async (_name, call, path) => {
      answer({ slug: SLUG });
      expect(await call()).toEqual({ slug: SLUG });
      expect(sent()).toMatchObject({
        method: 'post',
        url: `${BASE}${SLUG}/${path}`,
        body: undefined,
        csrf: 'csrf-123',
      });
    });

    it('removeCover DELETEs it', async () => {
      answer({ slug: SLUG });
      await eventsService.removeCover(SLUG);
      expect(sent()).toMatchObject({ method: 'delete', url: `${BASE}${SLUG}/cover/` });
    });

    it('calendarUrl, for every date or for one', () => {
      expect(eventsService.calendarUrl(SLUG)).toBe(`${BASE}${SLUG}/calendar.ics`);
      expect(eventsService.calendarUrl(SLUG, DATE)).toBe(
        `${BASE}${SLUG}/calendar.ics?date=${DATE}`
      );
    });
  });

  describe('paging', () => {
    const PAGERS: [string, (next: string) => Promise<unknown>][] = [
      ['list', (next) => eventsService.list({ when: 'past' }, next)],
      ['datesOf', (next) => eventsService.datesOf(SLUG, next)],
      ['attendees', (next) => eventsService.attendees(SLUG, DATE, next)],
    ];

    it.each(PAGERS)('%s follows next as it was sent', async (_name, page) => {
      answer(PAGE);
      const next = `${BASE}?city=US%7CIL%7Cspringfield&cursor=eyJv%3D%3D`;
      await page(next);
      expect(sent().url).toBe(next);
    });

    it.each(PAGERS)('%s refuses a next it should not follow', async (_name, page) => {
      answer(PAGE);
      for (const next of [
        'https://evil.example/api/v1/events/?cursor=x',
        '//evil.example/api/v1/events/?cursor=x',
        `${API_ORIGIN}.evil.example/api/v1/events/`,
        `${API_ORIGIN}//evil.example/api/v1/events/`,
        `${API_ORIGIN}/api/v1/auth/logout/`,
        'not a url',
      ]) {
        expect(await errorFrom(page(next)), next).toBeInstanceOf(EventRequestError);
      }
      expect(adapter).not.toHaveBeenCalled();
    });
  });

  describe('failures', () => {
    it('a 404 under one event is EventGone', async () => {
      fail(404, { message: 'Not found.' });
      for (const request of [
        () => eventsService.get(SLUG),
        () => eventsService.reply(SLUG, DATE, 'attending'),
        () => eventsService.reply(SLUG, DATE, null),
        () => eventsService.attendees(SLUG, DATE),
        () => eventsService.report(SLUG, 'spam', ''),
      ]) {
        expect(await errorFrom(request())).toBeInstanceOf(EventGone);
      }
    });

    it('a 404 on a list is a refused request', async () => {
      fail(404, { message: 'Invalid cursor', code: 'not_found' });
      for (const request of [
        () => eventsService.options(),
        () => eventsService.list({ when: 'upcoming' }),
        () => eventsService.datesOf(SLUG),
      ]) {
        const error = await errorFrom(request());
        expect(error).toBeInstanceOf(EventRequestError);
        expect(error).toMatchObject({ kind: 'refused', status: 404, code: 'not_found' });
      }
    });

    it('a 409 keeps its message, code and field', async () => {
      fail(409, {
        error: true,
        message: 'This date is cancelled.',
        code: 'date_cancelled',
        field: null,
        status_code: 409,
      });
      const error = await errorFrom(eventsService.reply(SLUG, DATE, 'attending'));
      expect(error).toBeInstanceOf(EventRequestError);
      expect(error).toMatchObject({
        kind: 'refused',
        status: 409,
        code: 'date_cancelled',
        field: null,
        message: 'This date is cancelled.',
      });
      expect((error as EventRequestError).fields).toEqual({});
    });

    it('fields holds the first message of each input, nested ones by dotted name', async () => {
      fail(400, {
        message: 'Invalid input.',
        code: 'invalid',
        field: 'reason',
        errors: {
          reason: ['Pick a reason.', 'Another.'],
          category: 'Not a category slug.',
          repeat: { until: ['Say when the repeat ends.'] },
          'repeat.interval': ['Every 1 or 2 weeks.'],
        },
      });
      expect(await errorFrom(eventsService.report(SLUG, 'spam', ''))).toMatchObject({
        field: 'reason',
        fields: {
          reason: 'Pick a reason.',
          category: 'Not a category slug.',
          'repeat.until': 'Say when the repeat ends.',
          'repeat.interval': 'Every 1 or 2 weeks.',
        },
      });
    });

    it("tells the server's general `detail` from an error on the report's detail input", async () => {
      fail(403, { message: 'No.', errors: { detail: 'No.' } });
      expect(await errorFrom(eventsService.report(SLUG, 'spam', ''))).toMatchObject({ fields: {} });
      fail(400, { message: 'Too long.', errors: { detail: ['Too long.'] } });
      expect(await errorFrom(eventsService.report(SLUG, 'spam', ''))).toMatchObject({
        fields: { detail: 'Too long.' },
      });
    });

    it('a 429 is rate_limited and keeps its code', async () => {
      fail(429, { message: 'Rate limit exceeded.', code: 'rate_limit_exceeded' });
      expect(await errorFrom(eventsService.get(SLUG))).toMatchObject({
        kind: 'rate_limited',
        status: 429,
        code: 'rate_limit_exceeded',
      });
    });

    it('a 500 is server, and its page never becomes the message', async () => {
      fail(502, '<html>Bad gateway</html>');
      const error = await errorFrom(eventsService.get(SLUG));
      expect(error).toMatchObject({ kind: 'server', status: 502, fields: {} });
      expect((error as Error).message).not.toContain('html');
    });

    it('no response is offline', async () => {
      adapter.mockImplementation(async (config) => {
        throw new AxiosError('Network Error', AxiosError.ERR_NETWORK, config);
      });
      const error = await errorFrom(eventsService.list({ when: 'upcoming' }));
      expect(error).toBeInstanceOf(EventRequestError);
      expect(error).toMatchObject({ kind: 'offline', fields: {} });
      expect((error as EventRequestError).status).toBeUndefined();
    });
  });

  describe('thread failures', () => {
    const requests: [string, () => Promise<unknown>][] = [
      ['create', () => eventsService.create({} as EventInput, 'key-1', 'local-meetups')],
      ['startThread', () => eventsService.startThread(SLUG, 'local-meetups')],
    ];

    describe.each(requests)('%s', (_name, request) => {
      it('a refused forum is told by its name', async () => {
        const refusal = "You can't post in that forum. Pick another.";
        fail(400, {
          error: true,
          message: `forum: ${refusal}`,
          code: 'invalid',
          status_code: 400,
          errors: { forum: [refusal] },
        });
        expect(await errorFrom(request())).toMatchObject({
          kind: 'refused',
          status: 400,
          code: 'invalid',
          // The server's prefix stays on `message`: the input's own text is in `fields`.
          message: `forum: ${refusal}`,
          fields: { forum: refusal },
        });
      });

      it('a refusal about no one input keeps its message', async () => {
        fail(400, {
          error: true,
          message: 'Post body is too large.',
          code: 'invalid',
          status_code: 400,
          errors: { non_field_errors: ['Post body is too large.'] },
        });
        expect(await errorFrom(request())).toMatchObject({
          kind: 'refused',
          message: 'Post body is too large.',
          fields: { non_field_errors: 'Post body is too large.' },
        });
      });

      it.each([
        ['event_over', 'This event is over.', { field: null }],
        [
          'failed',
          "The thread couldn't be started in that forum. Pick another forum.",
          {
            errors: { detail: "The thread couldn't be started in that forum. Pick another forum." },
          },
        ],
      ])('a 409 %s keeps its code and message', async (code, message, rest) => {
        fail(409, { error: true, message, code, status_code: 409, ...rest });
        const error = await errorFrom(request());
        expect(error).toMatchObject({ kind: 'refused', status: 409, code, message });
        expect((error as EventRequestError).fields).toEqual({});
      });

      it('a 429 is rate_limited', async () => {
        fail(429, {
          error: true,
          message: 'Rate limit exceeded. Please try again later.',
          code: 'rate_limit_exceeded',
          status_code: 429,
        });
        expect(await errorFrom(request())).toMatchObject({
          kind: 'rate_limited',
          status: 429,
          code: 'rate_limit_exceeded',
        });
      });
    });

    it('a 404 on startThread is EventGone', async () => {
      fail(404, { error: true, message: 'No Event matches the given query.', code: 'error' });
      expect(await errorFrom(eventsService.startThread(SLUG, 'local-meetups'))).toBeInstanceOf(
        EventGone
      );
    });
  });

  it('does not take the options answer for an event called "options"', async () => {
    answer({ can_create: true });
    expect(await errorFrom(eventsService.get('options'))).toBeInstanceOf(EventGone);
    expect(adapter).not.toHaveBeenCalled();
  });

  it('asks for one date of an event by its uuid', async () => {
    answer({ slug: SLUG });
    await eventsService.get(SLUG, 'd-1');
    expect(adapter.mock.calls.at(-1)?.[0]).toMatchObject({ params: { date: 'd-1' } });
  });
});
