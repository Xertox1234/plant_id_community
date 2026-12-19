import { useEffect, useId, useRef, useState } from 'react';
import Button from '../ui/Button';
import type { WriteOutcome } from './plantWrite';

const NAME_MAX = 200;
const NOTES_MAX = 5000;

interface EditableFieldProps {
  label: 'Name' | 'Notes';
  value: string;
  multiline: boolean;
  maxLength: number;
  /** Shown when the value is empty. */
  emptyText: string;
  save: (value: string) => Promise<WriteOutcome>;
  /** Told while the field is open, so the panel's Escape leaves it alone. */
  onLayer?: (layer: string, open: boolean) => void;
}

/**
 * One About row: the value and an Edit button; Edit swaps in a field with
 * Save / Cancel. Save keeps the field open with its message when the write
 * fails; closing returns focus to Edit. Escape in the field is Cancel: it
 * closes the field only, never the panel under it.
 */
function EditableField({
  label,
  value,
  multiline,
  maxLength,
  emptyText,
  save,
  onLayer,
}: EditableFieldProps) {
  const [editing, setEditing] = useState(false);
  const [text, setText] = useState(value);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const editWrapRef = useRef<HTMLDivElement>(null);
  const fieldRef = useRef<HTMLInputElement & HTMLTextAreaElement>(null);
  const wasEditing = useRef(false);
  const fieldId = useId();
  const layer = `about-${label.toLowerCase()}`;

  const onLayerRef = useRef(onLayer);
  useEffect(() => {
    onLayerRef.current = onLayer;
  }, [onLayer]);
  useEffect(() => {
    onLayerRef.current?.(layer, editing);
  }, [layer, editing]);
  useEffect(() => () => onLayerRef.current?.(layer, false), [layer]);

  useEffect(() => {
    if (editing) fieldRef.current?.focus();
    else if (wasEditing.current) editWrapRef.current?.querySelector('button')?.focus();
    wasEditing.current = editing;
  }, [editing]);

  const open = () => {
    setText(value);
    setError('');
    setEditing(true);
  };

  const trimmed = text.trim();
  const blankName = label === 'Name' && trimmed === '';

  const submit = async () => {
    if (saving || blankName) return;
    if (trimmed === value.trim()) {
      setEditing(false);
      return;
    }
    setSaving(true);
    setError('');
    const outcome = await save(label === 'Name' ? trimmed : text);
    setSaving(false);
    if (outcome.ok) setEditing(false);
    else setError(outcome.message);
  };

  const fieldClass =
    'w-full rounded-md border border-line bg-surface px-3 py-2 text-body text-ink focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30';

  return (
    <div className="border-t border-line py-2.5 first:border-t-0">
      {editing ? (
        <form
          onKeyDown={(e) => {
            // Escape is Cancel here, and only here. Stop it at React's root
            // listener so the panel's `document` listener never sees it: in a
            // browser the closed field's layer can be gone before that
            // listener runs, and it would close the panel too.
            if (e.key === 'Escape') {
              e.preventDefault();
              e.stopPropagation();
              setEditing(false);
            }
          }}
          onSubmit={(e) => {
            e.preventDefault();
            void submit();
          }}
        >
          <label htmlFor={fieldId} className="mb-1 block text-body-sm font-medium text-ink-2">
            {label}
          </label>
          {multiline ? (
            <textarea
              ref={fieldRef}
              id={fieldId}
              value={text}
              maxLength={maxLength}
              rows={4}
              onChange={(e) => setText(e.target.value)}
              className={`${fieldClass} resize-y`}
            />
          ) : (
            <input
              ref={fieldRef}
              id={fieldId}
              type="text"
              value={text}
              maxLength={maxLength}
              onChange={(e) => setText(e.target.value)}
              className={`${fieldClass} min-h-11`}
            />
          )}
          <div className="mt-2 flex gap-2">
            <Button
              type="submit"
              size="sm"
              loading={saving}
              disabled={blankName}
              className="min-h-11"
            >
              Save
            </Button>
            <Button
              size="sm"
              variant="outline"
              onClick={() => setEditing(false)}
              className="min-h-11"
            >
              Cancel
            </Button>
          </div>
          <p aria-live="polite" className={error ? 'mt-2 text-body-sm text-error' : 'sr-only'}>
            {error}
          </p>
        </form>
      ) : (
        <div className="flex items-start gap-3">
          <div className="min-w-0 flex-1">
            <p className="text-body-sm font-medium text-ink-3">{label}</p>
            <p
              className={`whitespace-pre-wrap text-body [overflow-wrap:anywhere] ${
                value.trim() ? 'text-ink' : 'text-ink-3'
              }`}
            >
              {value.trim() || emptyText}
            </p>
          </div>
          <div ref={editWrapRef} className="flex-none">
            <Button
              size="sm"
              variant="ghost"
              onClick={open}
              aria-label={`Edit ${label.toLowerCase()}`}
              className="min-h-11 min-w-11"
            >
              Edit
            </Button>
          </div>
        </div>
      )}
    </div>
  );
}

interface AboutSectionProps {
  name: string;
  notes: string;
  save: (body: { common_name?: string; notes?: string }) => Promise<WriteOutcome>;
  onLayer?: (layer: string, open: boolean) => void;
}

/** "About": the plant's name and notes, each edited inline. */
export default function AboutSection({ name, notes, save, onLayer }: AboutSectionProps) {
  const headingId = useId();
  return (
    <section aria-labelledby={headingId}>
      <h3 id={headingId} className="gt-h3 mb-1 text-ink">
        About
      </h3>
      <EditableField
        label="Name"
        value={name}
        multiline={false}
        maxLength={NAME_MAX}
        emptyText="No name"
        save={(v) => save({ common_name: v })}
        onLayer={onLayer}
      />
      <EditableField
        label="Notes"
        value={notes}
        multiline
        maxLength={NOTES_MAX}
        emptyText="No notes yet"
        save={(v) => save({ notes: v })}
        onLayer={onLayer}
      />
    </section>
  );
}
