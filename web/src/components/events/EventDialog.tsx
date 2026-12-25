import { useId, useRef, type ReactNode } from 'react';
import { useBodyScrollLock } from '../../hooks/useBodyScrollLock';
import { useModalFocus } from '../../hooks/useModalFocus';

interface EventDialogProps {
  open: boolean;
  title: string;
  /** The id of the text that says what is asked: a control of the dialog then takes focus. */
  describedBy?: string;
  onClose: () => void;
  children: ReactNode;
}

/** The events section's modal: centred at `sm` and up, a bottom sheet below. */
export default function EventDialog({
  open,
  title,
  describedBy,
  onClose,
  children,
}: EventDialogProps) {
  const dialogRef = useRef<HTMLDivElement>(null);
  const titleId = useId();
  useModalFocus(open, dialogRef, onClose);
  useBodyScrollLock(open);

  if (!open) return null;

  return (
    <div className="fixed inset-0 z-50 flex items-end justify-center sm:items-center sm:p-4">
      {/* A sibling, so a text selection dragged out of the dialog does not close it. */}
      <div
        data-testid="event-dialog-backdrop"
        aria-hidden="true"
        className="absolute inset-0 bg-abyss/70"
        onClick={onClose}
      />
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={describedBy}
        className="relative max-h-[92dvh] w-full max-w-md overflow-y-auto overscroll-contain rounded-t-xl bg-surface-2 p-5 pb-8 shadow-3 sm:rounded-xl sm:p-6"
      >
        <h2
          id={titleId}
          tabIndex={-1}
          data-autofocus={describedBy ? undefined : true}
          className="gt-h2 text-balance text-ink [overflow-wrap:anywhere] focus:outline-none"
        >
          {title}
        </h2>
        {children}
      </div>
    </div>
  );
}
