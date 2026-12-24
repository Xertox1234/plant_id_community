import Chip from '../ui/Chip';
import { SkeletonBlock } from '../forum/ForumSkeleton';
import type { EventFilters as Filters, EventOptions } from '../../types/events';

interface EventFiltersProps {
  filters: Filters;
  options: EventOptions | null;
  /** The options are still on their way, not missing. */
  loading: boolean;
  signedIn: boolean;
  onChange: (change: Partial<Filters>) => void;
}

/**
 * Whose events, which category, which city. A category or city in the URL that
 * the options do not list still shows, so it can be seen and taken off.
 */
export default function EventFilters({
  filters,
  options,
  loading,
  signedIn,
  onChange,
}: EventFiltersProps) {
  const { category, city, mine } = filters;
  const categories = options?.categories ?? [];
  const cities = options?.cities ?? [];
  const mayHost = options?.can_create || options?.has_hosted || mine === 'hosting';
  const toggle = (value: 'attending' | 'hosting') =>
    onChange({ mine: mine === value ? undefined : value });

  return (
    <div
      role="group"
      aria-label="Filters"
      className="-mx-4 mt-5 flex items-center gap-2 overflow-x-auto px-4 py-1 [scrollbar-width:none] sm:mx-0 sm:flex-wrap sm:overflow-visible sm:px-0 [&>*]:flex-none"
    >
      {signedIn && (
        <>
          <Chip
            className="min-h-11"
            active={mine === 'attending'}
            onClick={() => toggle('attending')}
          >
            Attending
          </Chip>
          {mayHost && (
            <Chip
              className="min-h-11"
              active={mine === 'hosting'}
              onClick={() => toggle('hosting')}
            >
              Hosting
            </Chip>
          )}
          {(loading || category || categories.length > 0) && (
            <span className="mx-1 h-6 w-px bg-line-2" aria-hidden="true" />
          )}
        </>
      )}
      {loading &&
        ['w-32', 'w-20', 'w-28'].map((width) => (
          <SkeletonBlock key={width} rounded="pill" className={`h-11 ${width}`} />
        ))}
      {!loading && category && !categories.some((c) => c.slug === category) && (
        <Chip className="min-h-11" active onClick={() => onChange({ category: undefined })}>
          Selected category
        </Chip>
      )}
      {categories.map(({ slug, name }) => (
        <Chip
          key={slug}
          className="min-h-11"
          active={category === slug}
          onClick={() => onChange({ category: category === slug ? undefined : slug })}
        >
          {name}
        </Chip>
      ))}
      {/* First on phones, where the row scrolls. */}
      {loading && city ? (
        <SkeletonBlock rounded="pill" className="h-11 w-40 max-sm:order-first" />
      ) : (
        <select
          aria-label="City"
          value={city ?? ''}
          onChange={(e) => onChange({ city: e.target.value || undefined })}
          className="min-h-11 max-w-56 rounded-pill border border-line bg-surface-2/60 px-4 text-body-sm font-medium text-ink-2 focus:outline-none focus:ring-2 focus:ring-secondary max-sm:order-first"
        >
          <option value="">All cities</option>
          {city && !cities.some((c) => c.key === city) && (
            <option value={city}>Selected city</option>
          )}
          {cities.map((c) => (
            <option key={c.key} value={c.key}>
              {c.label}
            </option>
          ))}
        </select>
      )}
    </div>
  );
}
