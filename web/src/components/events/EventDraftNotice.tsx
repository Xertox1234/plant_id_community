import Button from '../ui/Button';

interface EventDraftNoticeProps {
  /** Its photo could not be kept, and there is no other yet. */
  photoLost: boolean;
  /** It was sent, and nothing said whether it is live. */
  unconfirmed: boolean;
  disabled: boolean;
  onStartOver: () => void;
}

/** Above a form that opened with what the host had filled in before. */
export default function EventDraftNotice({
  photoLost,
  unconfirmed,
  disabled,
  onStartOver,
}: EventDraftNoticeProps) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 rounded-md border border-line-2 bg-surface-2 px-4 py-3 text-body text-ink-2">
      <div className="min-w-0 flex-1 basis-60">
        <p className="font-semibold text-ink">We kept what you filled in.</p>
        {photoLost && <p className="mt-1">Your photo has to be picked again.</p>}
        {unconfirmed && (
          <p className="mt-1">
            We couldn’t confirm that this event was published. It may already be live. Publish again
            before you change anything, and it won’t be listed twice.
          </p>
        )}
      </div>
      <Button
        size="sm"
        variant="outline"
        className="min-h-11"
        disabled={disabled}
        onClick={onStartOver}
      >
        Start over
      </Button>
    </div>
  );
}
