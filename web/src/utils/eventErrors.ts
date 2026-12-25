import { EventGone, EventRequestError } from '../services/eventsService';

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

/** The API has one code for this and for no permission: only Django's message tells them apart. */
const isCsrf = (error: EventRequestError) => error.status === 403 && /csrf/i.test(error.message);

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
    if (isCsrf(error)) return 'That didn’t go through. Try again.';
    if (error.status === 403) {
      return 'You can’t publish events right now. Hosting comes with a premium account.';
    }
  }
  return eventErrorText(error);
}

/** What a failed edit says, of an event or of one of its dates. */
export function saveErrorText(error: unknown): string {
  if (error instanceof EventGone) {
    return 'This event has been removed, so your changes can’t be saved.';
  }
  if (error instanceof EventRequestError) {
    if (isUnconfirmed(error)) {
      const again = error.kind === 'offline' ? 'Check your connection, then save' : 'Save';
      return `We couldn’t confirm that your changes were saved. ${again} again.`;
    }
    if (error.status === 401) {
      return 'Your session has expired. Log in again in another tab, then save.';
    }
    if (isCsrf(error)) return 'That didn’t go through. Try again.';
    if (error.status === 403) return 'You can’t edit this event any more.';
  }
  return eventErrorText(error);
}

/** Whether the member may not change the event, or not any more. */
export const isForbidden = (error: unknown) =>
  error instanceof EventRequestError && error.status === 403 && !isCsrf(error);

/**
 * What a refusal to cancel or put back on says when it surely did nothing and
 * can be tried again on the event as the page shows it. Null when the event has
 * to be loaded again: it may have happened, or the page is out of date.
 */
export function hostActionErrorText(error: unknown): string | null {
  if (error instanceof EventGone || isUnconfirmed(error)) return null;
  if (error instanceof EventRequestError) {
    if (error.status === 409 || isForbidden(error)) return null;
    if (error.status === 401) {
      return 'Your session has expired. Log in again in another tab, then try again.';
    }
    if (isCsrf(error)) return 'That didn’t go through. Try again.';
  }
  return eventErrorText(error);
}

/** Why `what`, a day or the event, could not be cancelled or put back on. */
export function hostActionRefusal(error: unknown, act: 'cancel' | 'restore', what: string): string {
  if (isForbidden(error)) return 'You can’t manage this event any more.';
  const so = act === 'cancel' ? 'so it can’t be cancelled.' : 'so it can’t come back on.';
  switch (error instanceof EventRequestError ? error.code : undefined) {
    case 'date_over':
    case 'event_over':
      return `${what} is over, ${so}`;
    case 'not_in_schedule':
      return `${what} is no longer in the schedule, ${so}`;
    case 'event_cancelled':
      return 'The whole event is cancelled. Put the event back on first.';
    default:
      return eventErrorText(error);
  }
}
