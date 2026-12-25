import { expect, it } from 'vitest';
import { publishErrorText, saveErrorText } from './eventErrors';
import { EventGone, EventRequestError } from '../services/eventsService';

const forbidden = (message: string) =>
  publishErrorText(
    new EventRequestError('refused', message, { status: 403, code: 'permission_denied' })
  );

it('explains a 403 as premium only when it is about the account', () => {
  expect(forbidden('You do not have permission to perform this action.')).toMatch(/premium/);
  expect(forbidden('CSRF Failed: CSRF token missing.')).toBe('That didn’t go through. Try again.');
});

it('says why an edit was not saved, and only that much', () => {
  const failed = (...args: ConstructorParameters<typeof EventRequestError>) =>
    saveErrorText(new EventRequestError(...args));
  expect(saveErrorText(new EventGone())).toMatch(/has been removed/);
  // The answer is what was lost: the changes may be there.
  expect(failed('offline', 'x')).toMatch(/couldn’t confirm.*Check your connection/);
  expect(failed('server', 'x', { status: 500 })).toMatch(/couldn’t confirm/);
  expect(failed('refused', 'x', { status: 401 })).toMatch(/session has expired/);
  expect(failed('refused', 'CSRF Failed: x', { status: 403 })).toMatch(/Try again/);
  expect(failed('refused', 'x', { status: 403 })).toBe('You can’t edit this event any more.');
  expect(failed('rate_limited', 'Too many requests. Try again later.', { status: 429 })).toBe(
    'Too many requests. Try again later.'
  );
  expect(failed('refused', 'This has already started.', { status: 409 })).toBe(
    'This has already started.'
  );
});
