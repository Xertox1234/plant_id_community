import { EventRequestError } from '../services/eventsService';

/** What a failed events request says to the member who made it. */
export function eventErrorText(error: unknown): string {
  if (!(error instanceof EventRequestError)) return 'Something went wrong. Try again.';
  if (error.status === 401) return 'Your session has expired. Log in again.';
  return error.message;
}
