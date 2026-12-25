import { EventRequestError } from '../services/eventsService';

/** What a failed events request says to the member who made it. */
export function eventErrorText(error: unknown): string {
  if (!(error instanceof EventRequestError)) return 'Something went wrong. Try again.';
  if (error.status === 401) return 'Your session has expired. Log in again.';
  if (error.code === 'daily_limit') {
    return 'You’ve published as many events as you can in 24 hours. Try again later.';
  }
  return error.message;
}

/** Whether the event may be live although the request failed. */
export const isUnconfirmed = (error: unknown): boolean =>
  error instanceof EventRequestError && (error.kind === 'offline' || error.kind === 'server');

/** What a failed publish says, where the host could lose a filled-in form or list it twice. */
export function publishErrorText(error: unknown): string {
  if (error instanceof EventRequestError) {
    if (isUnconfirmed(error)) {
      const check = error.kind === 'offline' ? 'Check your connection, then publish' : 'Publish';
      return `We couldn’t confirm that your event was published. It may already be live. ${check} again before you change anything, and it won’t be listed twice.`;
    }
    if (error.status === 401) {
      return 'Your session has expired. Log in again in another tab, then publish.';
    }
    // The API has one code for both: only Django's message tells them apart.
    if (error.status === 403 && /csrf/i.test(error.message)) {
      return 'That didn’t go through. Try again.';
    }
    if (error.status === 403) {
      return 'You can’t publish events right now. Hosting comes with a premium account.';
    }
  }
  return eventErrorText(error);
}
