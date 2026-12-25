import type { ReactNode } from 'react';

/** The look of a one-line input or select; its border colour is the caller's to add. */
export const INPUT =
  'min-h-11 w-full min-w-0 scroll-mt-32 rounded-sm border bg-surface-2/60 px-3 py-2 text-body-lg text-ink placeholder:text-ink-3 focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30 disabled:cursor-not-allowed disabled:bg-transparent disabled:text-ink-2 disabled:opacity-100 max-sm:text-base dark:scheme-dark';

interface FieldProps {
  /** The id of the input it labels. A group of buttons has none, and names itself. */
  id: string;
  label: string;
  hint?: string;
  /** The message under it, whichever of its inputs is wrong. */
  error?: string;
  className?: string;
  children: ReactNode;
}

/** A labelled input. Its hint is `${id}-hint` and its error `${id}-error`. */
export function Field({ id, label, hint, error, className = '', children }: FieldProps) {
  return (
    <div className={`min-w-0 ${className}`}>
      <label htmlFor={id} className="mb-1.5 block text-body font-semibold text-ink">
        {label}
      </label>
      {children}
      {hint && (
        <p id={`${id}-hint`} className="mt-1.5 text-body-sm text-ink-3">
          {hint}
        </p>
      )}
      <FieldError id={id} error={error} />
    </div>
  );
}

export function FieldError({ id, error }: { id: string; error?: string }) {
  if (!error) return null;
  return (
    <p id={`${id}-error`} className="mt-1.5 text-body-sm font-medium text-error">
      {error}
    </p>
  );
}

export function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="border-t border-line pt-6">
      <h2 className="gt-h3 mb-4 text-ink">{title}</h2>
      <div className="flex flex-col gap-4">{children}</div>
    </section>
  );
}

interface SwitchProps {
  id: string;
  label: string;
  hint: string;
  on: boolean;
  onChange: (on: boolean) => void;
  /** The message shown under it, whose id is `${id}-error`. */
  error?: string;
}

export function Switch({ id, label, hint, on, onChange, error }: SwitchProps) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={on}
      aria-labelledby={`${id}-label`}
      aria-describedby={error ? `${id}-hint ${id}-error` : `${id}-hint`}
      data-field={id}
      onClick={() => onChange(!on)}
      className="group flex min-h-11 w-full items-center justify-between gap-4 rounded-sm text-left disabled:cursor-not-allowed focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary"
    >
      <span>
        <span id={`${id}-label`} className="block text-body font-semibold text-ink">
          {label}
        </span>
        <span id={`${id}-hint`} className="block text-body-sm text-ink-3">
          {hint}
        </span>
      </span>
      <span
        className={`flex h-7 w-12 flex-none items-center rounded-pill border p-[3px] group-disabled:opacity-60 motion-safe:transition-colors ${
          on ? 'border-primary bg-primary' : 'border-line-2 bg-surface-3'
        }`}
        aria-hidden="true"
      >
        <span
          className={`h-5 w-5 rounded-full motion-safe:transition-transform ${
            on ? 'translate-x-5 bg-on-primary' : 'bg-ink-3'
          }`}
        />
      </span>
    </button>
  );
}

interface SegmentsProps<T extends string> {
  label: string;
  options: [value: T, label: string][];
  value: T;
  onChange: (value: T) => void;
}

/** One of a few, side by side. */
export function Segments<T extends string>({ label, options, value, onChange }: SegmentsProps<T>) {
  return (
    <div
      role="group"
      aria-label={label}
      className="flex rounded-pill border border-line bg-surface-2/60 p-1 sm:max-w-xs"
    >
      {options.map(([option, text]) => (
        <button
          key={option}
          type="button"
          aria-pressed={option === value}
          onClick={() => onChange(option)}
          className={`min-h-11 flex-1 rounded-pill px-4 text-body font-semibold focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary ${
            option === value ? 'bg-primary text-on-primary' : 'text-ink-2 hover:text-ink'
          }`}
        >
          {text}
        </button>
      ))}
    </div>
  );
}
