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
  const noneRef = useRef<HTMLParagraphElement>(null);
  const none = forums?.length === 0;
  const loading = !forums && !failed;

  // Try again goes once the list is in, and would take the focus with it.
  const { heldRef, holder } = useHeldFocus();
  useEffect(() => {
    if (!forums || !heldRef.current) return;
    heldRef.current = false;
    // With nothing to pick, the select is disabled and cannot take it.
    (noneRef.current ?? selectRef.current)?.focus();
  }, [forums, heldRef]);

  // A forum kept in a draft may have closed since. One just refused stays, as its
  // message would go with it.
  const missing = !!value && !error && !!forums && !forums.some((f) => f.slug === value);
  useEffect(() => {
    if (missing) onChange('');
  }, [missing, onChange]);

  // What is shown is what would be sent, also without a list that names it.
  const unlisted = !!value && !forums?.some((f) => f.slug === value);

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
        {unlisted && <option value={value}>The forum you picked</option>}
        {forums?.map((f) => (
          <option key={f.id} value={f.slug}>
            {shared.has(f.name) ? `${f.name} (${f.category_name})` : f.name}
          </option>
        ))}
      </select>
      {/* Always here, so that the text is heard when it comes. */}
      <div role="status">
        {none && (
          <p
            ref={noneRef}
            id={`${id}-none`}
            tabIndex={-1}
            className="mt-1.5 text-body-sm text-ink-3 focus:outline-none"
          >
            There’s no forum you can post in.
          </p>
        )}
      </div>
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
