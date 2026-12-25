import type { ReactNode } from 'react';
import Button from '../ui/Button';
import EventDialog from './EventDialog';

interface DangerDialogProps {
  title: string;
  /** What will happen, and to whom. */
  children: ReactNode;
  confirmLabel: string;
  cancelLabel: string;
  onConfirm: () => void;
  onClose: () => void;
}

/** Asks before something that takes dates off. Open while it is mounted. */
export default function DangerDialog({
  title,
  children,
  confirmLabel,
  cancelLabel,
  onConfirm,
  onClose,
}: DangerDialogProps) {
  return (
    <EventDialog open title={title} onClose={onClose}>
      <div className="mt-2 text-pretty text-body-lg text-ink-2">{children}</div>
      <div className="mt-6 flex flex-wrap justify-end gap-2">
        <Button variant="outline" className="min-h-11" onClick={onClose}>
          {cancelLabel}
        </Button>
        <button
          type="button"
          onClick={onConfirm}
          className="min-h-11 rounded-pill bg-error px-4 font-semibold text-on-error focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary focus-visible:ring-offset-2 focus-visible:ring-offset-surface-2 active:opacity-80"
        >
          {confirmLabel}
        </button>
      </div>
    </EventDialog>
  );
}
