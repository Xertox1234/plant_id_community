/** Asks before an event or one of its dates is cancelled or put back on. */
import DangerDialog from './DangerDialog';
import { cancelText, othersText } from './hostActionText';
import { dayText } from '../../utils/eventDates';
import type { HostActions } from '../../hooks/useHostActions';
import type { EventDetail } from '../../types/events';

interface HostActionDialogProps {
  event: EventDetail;
  /** Not staff looking after someone else’s event. */
  isHost: boolean;
  host: HostActions;
}

export default function HostActionDialog({ event, isHost, host }: HostActionDialogProps) {
  const { asking, sending, failure, run, close } = host;
  if (!asking) return null;
  const { act, row } = asking;
  const what = row ? dayText(row, event, 'short') : event.title;
  const shared = { failure, onConfirm: run, onClose: close };

  if (act === 'cancel') {
    const kind = row ? 'date' : 'event';
    return (
      <DangerDialog
        {...shared}
        title={`Cancel ${what}?`}
        confirmLabel={`Cancel ${kind}`}
        cancelLabel={`Keep ${kind}`}
        busy={sending && 'Cancelling…'}
      >
        {row
          ? `Anyone attending is told by push and email. ${othersText(event)}`
          : cancelText(event, isHost)}
      </DangerDialog>
    );
  }
  let text = 'Anyone attending is told.';
  if (!row) {
    const returns = event.repeat
      ? 'Its upcoming dates return, except any cancelled on their own,'
      : 'Its date returns,';
    text = `${returns} and anyone attending is told.`;
  }
  // The reason it was off, which the page would go on giving.
  const note = (row ?? (event.repeat ? null : event.upcoming_dates[0]))?.note;
  return (
    <DangerDialog
      {...shared}
      calm
      title={`Put ${what} back on?`}
      confirmLabel="Put it back on"
      cancelLabel="Keep it off"
      busy={sending && 'Putting it back on…'}
    >
      <p>{text}</p>
      {note && (
        <p className="mt-2 [overflow-wrap:anywhere]">
          {isHost ? 'Your' : 'The'} note “{note}” stays on the page.
        </p>
      )}
    </DangerDialog>
  );
}
