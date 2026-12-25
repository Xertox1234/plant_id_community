import { expect, it } from 'vitest';
import { publishErrorText } from './eventErrors';
import { EventRequestError } from '../services/eventsService';

const forbidden = (message: string) =>
  publishErrorText(
    new EventRequestError('refused', message, { status: 403, code: 'permission_denied' })
  );

it('explains a 403 as premium only when it is about the account', () => {
  expect(forbidden('You do not have permission to perform this action.')).toMatch(/premium/);
  expect(forbidden('CSRF Failed: CSRF token missing.')).toBe('That didn’t go through. Try again.');
});
