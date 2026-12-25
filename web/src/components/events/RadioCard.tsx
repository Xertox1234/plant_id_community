import type { Ref } from 'react';

interface RadioCardProps {
  /** Shared by the cards of one group. */
  name: string;
  value: string;
  label: string;
  hint?: string;
  checked: boolean;
  onChange: () => void;
  ref?: Ref<HTMLInputElement>;
}

/** One answer of a question in a dialog, the whole card to press. */
export default function RadioCard({
  name,
  value,
  label,
  hint,
  checked,
  onChange,
  ref,
}: RadioCardProps) {
  return (
    <label className="relative flex cursor-pointer items-center gap-3 rounded-md border border-line-2 p-3.5 text-body-lg font-semibold text-ink hover:bg-surface-3/60 has-checked:border-primary has-checked:bg-surface-3 has-focus-visible:ring-2 has-focus-visible:ring-secondary">
      <input
        ref={ref}
        type="radio"
        name={name}
        value={value}
        checked={checked}
        onChange={onChange}
        className="peer sr-only"
      />
      <span
        aria-hidden="true"
        className="h-5 w-5 flex-none rounded-full border-2 border-ink-3 peer-checked:border-[6px] peer-checked:border-primary"
      />
      <span className="min-w-0">
        {label}
        {hint && <span className="block text-body font-normal text-ink-2">{hint}</span>}
      </span>
    </label>
  );
}
