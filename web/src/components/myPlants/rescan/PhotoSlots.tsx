import { useEffect, useId, useState } from 'react';
import { Camera, X } from 'lucide-react';
import { DIAGNOSE_ROLES, type ScanRole } from '../../../types/scans';

/** The phone's chips and prompts, in slot order. */
const SLOT_COPY: Record<ScanRole, { chip: string; prompt: string }> = {
  problem: { chip: 'Problem', prompt: 'Point at the problem' },
  leaf: { chip: 'Leaf', prompt: 'Now the whole leaf' },
  whole: { chip: 'Whole', prompt: 'Whole plant' },
  flower: { chip: 'Flower', prompt: 'A flower, if it has one' },
};

interface PhotoSlotsProps {
  value: Partial<Record<ScanRole, Blob>>;
  /** A chosen file (not yet prepared) or null for Remove. */
  onChange: (role: ScanRole, blob: Blob | null) => void;
  errors: Partial<Record<ScanRole, string>>;
  disabled: boolean;
  /** Roles whose chosen photo is still being prepared. */
  preparing?: Partial<Record<ScanRole, boolean>>;
}

/** A preview URL for a blob, revoked when the blob changes or the slot unmounts. */
function usePreview(blob: Blob | undefined): string | null {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    if (!blob) {
      setUrl(null);
      return;
    }
    const next = URL.createObjectURL(blob);
    setUrl(next);
    return () => URL.revokeObjectURL(next);
  }, [blob]);
  return url;
}

function Slot({
  role,
  blob,
  error,
  disabled,
  preparing,
  onChange,
}: {
  role: ScanRole;
  blob: Blob | undefined;
  error: string | undefined;
  disabled: boolean;
  preparing: boolean;
  onChange: PhotoSlotsProps['onChange'];
}) {
  const url = usePreview(blob);
  const errorId = useId();
  const { chip, prompt } = SLOT_COPY[role];
  const filled = Boolean(blob);

  return (
    <div className="min-w-0">
      <div className="relative">
        <label
          className={`relative block aspect-[20/17] overflow-hidden rounded-md md:aspect-[3/4] has-[input:focus-visible]:ring-2 has-[input:focus-visible]:ring-secondary has-[input:focus-visible]:ring-offset-2 has-[input:focus-visible]:ring-offset-surface-2 ${
            disabled ? 'cursor-not-allowed opacity-55' : 'cursor-pointer'
          } ${
            filled
              ? 'bg-surface-3'
              : `grid place-items-center border-[1.5px] border-dashed bg-surface/60 text-primary transition-colors ${
                  error ? 'border-error' : 'border-line-2'
                } ${disabled ? '' : 'hover:bg-surface-3'}`
          }`}
        >
          <input
            type="file"
            accept="image/*"
            className="sr-only"
            disabled={disabled}
            aria-label={`${filled ? 'Replace' : 'Add'} ${chip} photo`}
            aria-describedby={error ? errorId : undefined}
            aria-invalid={error ? true : undefined}
            onChange={(e) => {
              const picked = e.target.files?.[0];
              // Cleared so choosing the same file again still fires a change.
              e.target.value = '';
              if (picked) onChange(role, picked);
            }}
          />
          {filled && url ? (
            <img src={url} alt="" className="h-full w-full object-cover" />
          ) : (
            <span
              aria-hidden="true"
              className="grid h-10 w-10 place-items-center rounded-pill bg-surface"
            >
              {preparing ? (
                <span className="h-4 w-4 rounded-pill border-2 border-primary/25 border-t-primary motion-safe:animate-spin" />
              ) : (
                <Camera className="h-[18px] w-[18px]" />
              )}
            </span>
          )}
        </label>
        {filled && !disabled && (
          <button
            type="button"
            onClick={() => onChange(role, null)}
            aria-label={`Remove ${chip} photo`}
            className="absolute right-1.5 top-1.5 grid h-8 w-8 place-items-center rounded-pill bg-surface/90 text-ink shadow-1 transition-colors hover:bg-surface focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary"
          >
            <X aria-hidden="true" className="h-3.5 w-3.5" strokeWidth={2.4} />
          </button>
        )}
      </div>
      <p className="mt-2 flex items-baseline gap-1.5 text-body-sm font-bold text-ink">
        {chip}
        {role === 'problem' && <span className="text-xs font-semibold text-clay">Required</span>}
      </p>
      <p className="text-body-sm leading-snug text-ink-3">{prompt}</p>
      {error && (
        <p id={errorId} className="mt-1 text-body-sm leading-snug text-error">
          {error}
        </p>
      )}
    </div>
  );
}

/** The four photo slots of a re-scan: a 2×2 grid on a phone, a row of four from md. */
export default function PhotoSlots({
  value,
  onChange,
  errors,
  disabled,
  preparing = {},
}: PhotoSlotsProps) {
  return (
    <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
      {DIAGNOSE_ROLES.map((role) => (
        <Slot
          key={role}
          role={role}
          blob={value[role]}
          error={errors[role]}
          disabled={disabled}
          preparing={Boolean(preparing[role])}
          onChange={onChange}
        />
      ))}
    </div>
  );
}
