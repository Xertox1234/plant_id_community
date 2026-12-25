import type { ReactNode, Ref } from 'react';
import { MapPin, Repeat, Video } from 'lucide-react';
import ExternalLink from './ExternalLink';
import { dayText, dayTile, timeWithZone } from '../../utils/eventDates';
import { safeExternalUrl } from '../../utils/externalUrl';
import type { EventDateRow, EventDetail } from '../../types/events';

interface FactProps {
  icon: ReactNode;
  title: string;
  titleRef?: Ref<HTMLParagraphElement>;
  children?: ReactNode;
}

function Fact({ icon, title, titleRef, children }: FactProps) {
  return (
    <div className="flex items-center gap-3.5">
      <span
        aria-hidden="true"
        className="grid h-12 w-12 flex-none place-items-center overflow-hidden rounded-sm border border-line-2 bg-surface-2"
      >
        {icon}
      </span>
      <div className="min-w-0 [overflow-wrap:anywhere]">
        <p
          ref={titleRef}
          tabIndex={titleRef ? -1 : undefined}
          className="scroll-mt-24 text-body-lg font-semibold text-ink focus:outline-none"
        >
          {title}
        </p>
        <div className="text-body text-ink-2">{children}</div>
      </div>
    </div>
  );
}

interface EventFactsProps {
  event: EventDetail;
  row: EventDateRow | null;
  /** Takes focus when the reader picks another date. */
  whenRef: Ref<HTMLParagraphElement>;
}

/** When and where, and the host's note for the day. */
export default function EventFacts({ event, row, whenRef }: EventFactsProps) {
  const tile = row && dayTile(row, event);
  const joinUrl = safeExternalUrl(event.online_url);
  const city = [event.city, event.region].filter(Boolean).join(', ');
  const [place, ...rest] = [event.venue_name, event.address, city].filter(Boolean);

  return (
    <div className="flex flex-col gap-3.5">
      {row && tile && (
        <Fact
          titleRef={whenRef}
          title={dayText(row, event, 'long')}
          icon={
            <span className="grid w-full self-stretch text-center">
              <span className="bg-surface-3 py-0.5 text-micro font-semibold text-ink-2">
                {tile.month}
              </span>
              <span className="text-lead font-semibold leading-none text-ink">{tile.day}</span>
            </span>
          }
        >
          <p>{timeWithZone(row, event)}</p>
          {event.repeat_text && (
            <p className="mt-0.5 flex items-center gap-1.5 text-body-sm text-ink-3">
              <Repeat className="h-3.5 w-3.5 flex-none" aria-hidden="true" />
              <span>{event.repeat_text}</span>
            </p>
          )}
        </Fact>
      )}
      {!event.is_online && place && (
        <Fact icon={<MapPin className="h-5 w-5 text-secondary" />} title={place}>
          {rest.join(', ')}
        </Fact>
      )}
      {(event.is_online || joinUrl) && (
        <Fact
          icon={<Video className="h-5 w-5 text-secondary" />}
          title={event.is_online ? 'Online' : 'Also online'}
        >
          {joinUrl && <ExternalLink url={joinUrl}>Open the join link</ExternalLink>}
        </Fact>
      )}
      {row?.note && !row.cancelled && (
        <p className="rounded-sm bg-tertiary/12 px-3.5 py-2.5 text-body font-medium text-ink [overflow-wrap:anywhere]">
          From the host: {row.note}
        </p>
      )}
    </div>
  );
}
