import { useState } from 'react';
import { ShoppingBasket, Sprout, Store, Tag, type LucideIcon } from 'lucide-react';
import type { TileTone } from '../ui/Tile';
import type { EventSummary } from '../../types/events';

/** The app's own categories; admins can add others, which look like "Other". */
const LOOKS = new Map<string, [LucideIcon, TileTone]>([
  ['farmers-market', [ShoppingBasket, 'sage']],
  ['market', [Tag, 'orchid']],
  ['store-promo', [Store, 'pollen']],
]);
const OTHER: [LucideIcon, TileTone] = [Sprout, 'bloom'];

interface EventCoverProps {
  event: Pick<EventSummary, 'cover_url' | 'category'>;
  /** Size, radius and any fading. */
  className?: string;
  iconClassName?: string;
}

/** An event's photo, or its category's tile without one or when it fails to load. */
export default function EventCover({
  event,
  className = '',
  iconClassName = 'h-8 w-8',
}: EventCoverProps) {
  const [failedSrc, setFailedSrc] = useState<string | null>(null);
  const src = event.cover_url;

  if (src && src !== failedSrc) {
    return (
      <img
        src={src}
        alt=""
        loading="lazy"
        decoding="async"
        onError={() => setFailedSrc(src)}
        className={`object-cover ${className}`}
      />
    );
  }
  const [Icon, tone] = LOOKS.get(event.category.slug) ?? OTHER;
  return (
    <div
      data-tone={tone}
      aria-hidden="true"
      className={`grid place-items-center text-abyss ${className}`}
      style={{ background: `var(--gt-tile-${tone})` }}
    >
      <Icon className={iconClassName} strokeWidth={1.4} />
    </div>
  );
}
