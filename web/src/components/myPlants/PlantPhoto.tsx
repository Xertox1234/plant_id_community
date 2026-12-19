import { useState } from 'react';
import { Leaf } from 'lucide-react';
import { placeholderTone } from '../../utils/myPlantsLabels';

interface PlantPhotoProps {
  src: string | null;
  /** Picks the placeholder's accent, so it is stable per plant. */
  toneKey: string;
  className?: string;
}

/**
 * A plant photo that fills its box. No photo, or one that fails to load
 * (session expired, scan erased), shows the accent placeholder: never a
 * broken-image icon. The failure is remembered per URL, so a new URL after a
 * reload is tried again.
 */
export default function PlantPhoto({ src, toneKey, className = '' }: PlantPhotoProps) {
  const [failedSrc, setFailedSrc] = useState<string | null>(null);

  if (src && failedSrc !== src) {
    return (
      <img
        src={src}
        alt=""
        loading="lazy"
        decoding="async"
        onError={() => setFailedSrc(src)}
        className={`block h-full w-full object-cover ${className}`}
      />
    );
  }

  return (
    <div
      data-placeholder=""
      aria-hidden="true"
      className={`grid h-full w-full place-items-center text-abyss/70 ${className}`}
      style={{ background: `var(--gt-tile-${placeholderTone(toneKey)})` }}
    >
      <Leaf className="h-[38%] w-[38%]" strokeWidth={1.25} />
    </div>
  );
}
