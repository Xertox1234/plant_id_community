/** The forum an event's thread is to be started in. The value is its slug. */
import { useEffect, useRef, useState } from 'react';
import { Field } from './EventFormFields';
import { INPUT } from './fieldStyles';
import Button from '../ui/Button';
import { useHeldFocus } from '../../hooks/useHeldFocus';
import { usePostableForums } from '../../hooks/usePostableForums';

interface ForumFieldProps {
  id: string;
  value: string;
  onChange: (value: string) => void;
  error?: string;
}

export default function ForumField({ id, value, onChange, error }: ForumFieldProps) {
  const { forums, failed, retry } = usePostableForums(true);
  const [retried, setRetried] = useState(false);
  const selectRef = useRef<HTMLSelectElement>(null);
  const none = forums?.length === 0;
  const loading = !forums && !failed;

  // Try again goes once the list is in, and would take the focus with it.
  const { heldRef, holder } = useHeldFocus();
  useEffect(() => {
    if (!forums || !heldRef.current) return;
    heldRef.current = false;
    selectRef.current?.focus();
  }, [forums, heldRef]);

  const shared = new Set(
    forums?.map((f) => f.name).filter((name, i, names) => names.indexOf(name) !== i)
  );
  const described = [none && `${id}-none`, error && `${id}-error`].filter(Boolean).join(' ');

  return (
    <Field id={id} label="Forum" error={error}>
      <select
        ref={selectRef}
        id={id}
        data-field="forum"
        value={value}
        onChange={(e) => onChange(e.target.value)}
        disabled={!forums || none}
        aria-invalid={error ? true : undefined}
        aria-describedby={described || undefined}
        className={`${INPUT} ${error ? 'border-error' : 'border-line-2'}`}
      >
        <option value="">{loading ? 'Loading...' : 'Pick a forum'}</option>
        {forums?.map((f) => (
          <option key={f.id} value={f.slug}>
            {shared.has(f.name) ? `${f.name} (${f.category_name})` : f.name}
          </option>
        ))}
      </select>
      {none && (
        <p id={`${id}-none`} className="mt-1.5 text-body-sm text-ink-3">
          There’s no forum you can post in.
        </p>
      )}
      {!forums && failed && (
        <p role="alert" className="mt-1.5 text-body-sm font-medium text-error">
          The forums didn’t load.
        </p>
      )}
      {!forums && (failed || retried) && (
        // Stays through the retry, so that the focus stays on it.
        <Button
          {...holder}
          variant="outline"
          className="mt-2 min-h-11"
          loading={!failed}
          onClick={() => {
            setRetried(true);
            retry();
          }}
        >
          Try again
        </Button>
      )}
    </Field>
  );
}
