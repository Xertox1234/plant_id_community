import { useId, type ReactNode } from 'react';
import { CircleAlert } from 'lucide-react';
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
  /** Not a danger after all, but still people to be told. */
  calm?: boolean;
  /** What the confirming button says while it is at work; nothing can be pressed then. */
  busy?: string | false;
  failure?: string;
}

/**
 * Asks before something that reaches the people attending. Open while it is
 * mounted, with focus on the answer that changes nothing.
 */
export default function DangerDialog({
  title,
  children,
  confirmLabel,
  cancelLabel,
  onConfirm,
  onClose,
  calm = false,
  busy = false,
  failure,
}: DangerDialogProps) {
  const textId = useId();
  const close = () => {
    if (!busy) onClose();
  };
  return (
    <EventDialog open title={title} describedBy={textId} onClose={close}>
      <div id={textId} className="mt-2 text-pretty text-body-lg text-ink-2">
        {children}
      </div>
      {failure && (
        <p className="mt-4 flex items-start gap-1.5 text-body font-medium text-ink">
          <CircleAlert className="mt-0.5 h-4 w-4 flex-none text-error" aria-hidden="true" />
          {failure}
        </p>
      )}
      <div className="mt-6 flex flex-wrap justify-end gap-2">
        <Button
          variant="outline"
          className="min-h-11"
          data-autofocus
          aria-disabled={!!busy || undefined}
          onClick={close}
        >
          {cancelLabel}
        </Button>
        {calm ? (
          <Button className="min-h-11" onClick={onConfirm} loading={!!busy} loadingText={busy}>
            {confirmLabel}
          </Button>
        ) : (
          <button
            type="button"
            onClick={() => !busy && onConfirm()}
            aria-disabled={!!busy || undefined}
            aria-busy={!!busy || undefined}
            className="min-h-11 rounded-pill bg-error px-4 font-semibold text-on-error focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary focus-visible:ring-offset-2 focus-visible:ring-offset-surface-2 active:opacity-80 aria-disabled:cursor-not-allowed aria-disabled:opacity-60"
          >
            {busy || confirmLabel}
          </button>
        )}
      </div>
    </EventDialog>
  );
}
