import { useId, useRef, useState, type FormEvent } from 'react';
import { CircleAlert } from 'lucide-react';
import Button from '../ui/Button';
import EventDialog from './EventDialog';
import RadioCard from './RadioCard';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { EventGone, eventsService } from '../../services/eventsService';
import { eventErrorText } from '../../utils/eventErrors';
import type { ReportReason } from '../../types/events';

const REASONS: [ReportReason, string][] = [
  ['spam', 'Spam'],
  ['wrong_info', 'Wrong information'],
  ['unsafe', 'Unsafe'],
  ['other', 'Something else'],
];

interface ReportDialogProps {
  open: boolean;
  slug: string;
  onClose: () => void;
  onSent: () => void;
  /** The event was removed meanwhile. */
  onGone: () => void;
}

export default function ReportDialog({ open, onClose, ...form }: ReportDialogProps) {
  return (
    <EventDialog open={open} title="Report this event" onClose={onClose}>
      <ReportForm onClose={onClose} {...form} />
    </EventDialog>
  );
}

/** Mounted only while the dialog is open, so each opening starts empty. */
function ReportForm({ slug, onClose, onSent, onGone }: Omit<ReportDialogProps, 'open'>) {
  const announce = useAnnounce();
  const name = useId();
  const errorId = useId();
  const [reason, setReason] = useState<ReportReason | null>(null);
  const [detail, setDetail] = useState('');
  const [missing, setMissing] = useState(false);
  const [failure, setFailure] = useState('');
  const [sending, setSending] = useState(false);
  const sendingRef = useRef(false);
  const firstRef = useRef<HTMLInputElement>(null);

  const send = async (e: FormEvent) => {
    e.preventDefault();
    if (sendingRef.current) return;
    if (!reason) {
      setMissing(true);
      firstRef.current?.focus();
      return;
    }
    sendingRef.current = true;
    setSending(true);
    setFailure('');
    try {
      await eventsService.report(slug, reason, detail.trim());
      onSent();
    } catch (error) {
      if (error instanceof EventGone) {
        onGone();
        return;
      }
      const text = eventErrorText(error);
      setFailure(text);
      announce(text, 'assertive');
    } finally {
      sendingRef.current = false;
      setSending(false);
    }
  };

  return (
    <form noValidate onSubmit={(e) => void send(e)}>
      <fieldset
        className="mt-4 flex flex-col gap-2"
        aria-describedby={missing ? errorId : undefined}
      >
        <legend className="sr-only">Reason</legend>
        {REASONS.map(([value, label], i) => (
          <RadioCard
            key={value}
            ref={i === 0 ? firstRef : undefined}
            name={name}
            value={value}
            label={label}
            checked={reason === value}
            onChange={() => {
              setReason(value);
              setMissing(false);
            }}
          />
        ))}
        {missing && (
          <p id={errorId} className="flex items-center gap-1.5 text-body font-medium text-ink">
            <CircleAlert className="h-4 w-4 flex-none text-error" aria-hidden="true" />
            Pick a reason.
          </p>
        )}
      </fieldset>
      <label className="mt-4 block">
        <span className="mb-1.5 block text-body font-semibold text-ink">
          Anything else we should know? <span className="font-normal text-ink-3">Optional</span>
        </span>
        <textarea
          rows={3}
          maxLength={1000}
          value={detail}
          onChange={(e) => setDetail(e.target.value)}
          // 16px on phones: iOS zooms the page into a smaller field.
          className="w-full rounded-sm border border-line-2 bg-surface-2/60 px-3 py-2 text-body-lg text-ink focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30 max-sm:text-base"
        />
      </label>
      {failure && (
        <p className="mt-3 flex items-center gap-1.5 text-body font-medium text-ink">
          <CircleAlert className="h-4 w-4 flex-none text-error" aria-hidden="true" />
          {failure}
        </p>
      )}
      <div className="mt-6 flex flex-wrap justify-end gap-2">
        <Button variant="outline" className="min-h-11" onClick={onClose}>
          Back
        </Button>
        <Button type="submit" className="min-h-11" loading={sending} loadingText="Sending…">
          Send report
        </Button>
      </div>
    </form>
  );
}
