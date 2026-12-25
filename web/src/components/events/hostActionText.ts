/**
 * What cancelling reaches, in words. How many are told is known for the whole
 * event only, and only to its host: staff who attend are in the number, but are
 * not told of what they did themselves.
 */
import type { EventDetail } from '../../types/events';

const allDates = (dates: number) =>
  dates === 2 ? 'Both upcoming dates' : `All ${dates} upcoming dates`;

/** For the question before the whole event is cancelled. */
export function cancelText({ cancel_scope, repeat }: EventDetail, isHost: boolean): string {
  const { dates = 1, people = 0 } = cancel_scope ?? {};
  const how = 'told by push and email.';
  const them =
    people === 1 ? `the 1 person attending is ${how}` : `the ${people} people attending are ${how}`;
  const what =
    dates > 1
      ? `${allDates(dates)} are cancelled`
      : repeat
        ? 'Its one upcoming date is cancelled'
        : '';
  let text: string;
  if (isHost && people === 0) {
    text = `${what && `${what}. `}Nobody else is attending yet, so there’s no one to tell.`;
  } else {
    const told = isHost ? them : `anyone attending is ${how}`;
    text = what ? `${what}, and ${told}` : told[0].toUpperCase() + told.slice(1);
  }
  return `${text} The page stays up, marked as cancelled.`;
}

/** The same in short, for the choice between one date and all of a repeating event. */
export function cancelHint({ cancel_scope }: EventDetail, isHost: boolean): string {
  const { dates = 1, people = 0 } = cancel_scope ?? {};
  const all = dates > 1 ? allDates(dates) : 'Its one upcoming date';
  if (!isHost) return `${all}. Anyone attending is told.`;
  if (people === 0) return `${all}. Nobody else is attending yet.`;
  return `${all}, ${people} ${people === 1 ? 'person' : 'people'} attending`;
}

/** What becomes of the other dates when only one is cancelled. */
export const othersText = (event: EventDetail) =>
  (event.cancel_scope?.dates ?? 0) > 1 ? 'The other dates stay on.' : 'No other date is on.';
