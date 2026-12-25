/** The forum's hero when no topic is featured: the next event, wherever it is. */
import Button from '../ui/Button';
import ButtonLink from '../ui/ButtonLink';
import HeroCard from '../ui/HeroCard';
import EventCover from '../events/EventCover';
import { dayText, timeWithZone } from '../../utils/eventDates';
import { datePath } from '../../utils/eventRows';
import type { DateCard } from '../../types/events';

interface NextEventHeroProps {
  row: DateCard;
  onBrowse: () => void;
}

export default function NextEventHero({ row, onBrowse }: NextEventHeroProps) {
  const { event } = row;
  const place = event.is_online
    ? 'Online'
    : [event.venue_name, event.city, event.region].filter(Boolean).join(', ');
  return (
    <div className="@container">
      <HeroCard
        eyebrow="Community event"
        title={<span className="[overflow-wrap:anywhere]">{event.title}</span>}
        description={
          <>
            <span className="block font-semibold text-ink">
              {dayText(row, event, 'short')}, {timeWithZone(row, event)}
            </span>
            {place && <span className="block [overflow-wrap:anywhere]">{place}</span>}
          </>
        }
        actions={
          <>
            <ButtonLink to={datePath(row)} variant="primary">
              View event
            </ButtonLink>
            <Button variant="ghost" onClick={onBrowse}>
              Browse boards
            </Button>
          </>
        }
        art={
          // The width of HeroCard's art column, less its padding and gap: a cover
          // without a photo has none of its own to fill it with.
          <EventCover
            event={event}
            iconClassName="h-14 w-14"
            className="aspect-[4/3] w-[min(360px,calc(100cqw-4.25rem))] rounded-md md:w-[min(360px,calc((100cqw-7.25rem)*0.375))]"
          />
        }
      />
    </div>
  );
}
