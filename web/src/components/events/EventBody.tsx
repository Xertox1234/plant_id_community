/**
 * One event: what, when, where, the viewer's reply, the other dates. The same
 * body serves the page and the side panel. Give it `key={event.slug}`: replies
 * being sent and open lists belong to one event.
 */
import { useEffect, useRef, useState } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import Attendees from './Attendees';
import EventActions from './EventActions';
import EventCover from './EventCover';
import EventDiscussion from './EventDiscussion';
import EventFacts from './EventFacts';
import EventPhotoNotice from './EventPhotoNotice';
import ExternalLink from './ExternalLink';
import HostActionDialog from './HostActionDialog';
import HostBar from './HostBar';
import MemberName from './MemberName';
import OtherDates from './OtherDates';
import ReplyCard from './ReplyCard';
import ReportDialog from './ReportDialog';
import StartThreadDialog from './StartThreadDialog';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useAuth } from '../../contexts/AuthContext';
import { useEventReplies } from '../../hooks/useEventReplies';
import { useHostActions } from '../../hooks/useHostActions';
import { useAttendees, type EventAnswer, type EventChange } from '../../hooks/useEvents';
import { useMediaQuery } from '../../hooks/useMediaQuery';
import { eventsService } from '../../services/eventsService';
import { THREAD_FAILED, threadFailureText } from '../../utils/eventErrors';
import { patchDate, shownDate } from '../../utils/eventRows';
import { safeExternalUrl } from '../../utils/externalUrl';
import type { EventDetail, EventsOutletContext, JustPublished, Reply } from '../../types/events';

interface EventBodyProps {
  event: EventDetail;
  /** The date asked for, which the event may not have. */
  dateUuid: string | null;
  onDateChange: (uuid: string) => void;
  /** Takes a change to make to the event as it is by then. */
  onEventChange: (change: EventChange) => void;
  /** The list the event was opened from, if it is still there. */
  list?: EventsOutletContext | null;
  onReload: () => Promise<EventAnswer>;
  layout: 'page' | 'panel';
}

export default function EventBody({
  event,
  dateUuid,
  onDateChange,
  onEventChange,
  list,
  onReload,
  layout,
}: EventBodyProps) {
  const { user } = useAuth();
  const announce = useAnnounce();
  const navigate = useNavigate();
  const { pathname, search, state } = useLocation();
  const wide = useMediaQuery('(min-width: 1024px)') && layout === 'page';
  const signedIn = user !== null;
  const isHost = signedIn && user.username === event.host.username;

  const shown = shownDate(event, dateUuid);
  const uuid = shown?.uuid;
  const cancelled = event.status === 'cancelled' || !!shown?.cancelled;
  const over = event.past_dates.some((row) => row.uuid === uuid);
  const closed = cancelled || over;

  const reload = async () => {
    const now = await onReload();
    if (now === 'gone') list?.removeRows(event.slug);
    return now;
  };
  const replies = useEventReplies({
    event,
    shown: uuid,
    onDateChange: (id, partial) => onEventChange((e) => patchDate(e, id, partial)),
    list,
    onReload: reload,
    onStay: onDateChange,
  });
  const host = useHostActions({
    event,
    shown,
    over,
    dateUuid,
    list,
    onEventChange,
    onReload: reload,
    onStay: onDateChange,
  });
  const attendees = useAttendees(
    event.slug,
    signedIn && !cancelled && uuid ? uuid : null,
    shown?.my_reply === 'attending'
  );

  // The row a reader picks leaves the list, so focus goes to the date it opened.
  const whenRef = useRef<HTMLParagraphElement>(null);
  const pickedRef = useRef<string | null>(null);
  const pick = (picked: string) => {
    pickedRef.current = picked;
    onDateChange(picked);
  };
  // Also when the panel's Next steps to another date of this event.
  const { leaveDate } = replies;
  useEffect(() => leaveDate(), [dateUuid, leaveDate]);
  useEffect(() => {
    if (pickedRef.current === uuid) whenRef.current?.focus();
    pickedRef.current = null;
  }, [uuid]);

  // A refused reply can take the pressed button away: its replacement has the news.
  const closedRef = useRef<HTMLParagraphElement>(null);
  const refusedHere = replies.refusedDate === uuid;
  useEffect(() => {
    if (closed && refusedHere && document.activeElement === document.body) {
      closedRef.current?.focus({ preventScroll: true });
    }
  }, [closed, refusedHere]);

  // The button pressed can go with what it did. A date that came back has focus
  // then, and otherwise the news, which is read out for that alone.
  const newsRef = useRef<HTMLParagraphElement>(null);
  const { ended } = host;
  const endedRef = useRef(ended);
  useEffect(() => {
    if (endedRef.current === ended) return;
    endedRef.current = ended;
    if (!ended) return;
    if (document.activeElement === document.body) {
      const { restored } = ended;
      const target =
        restored &&
        (restored === uuid ? whenRef.current : document.getElementById(`other-date-${restored}`));
      (target || newsRef.current)?.focus({ preventScroll: true });
    }
    if (document.activeElement !== newsRef.current) announce(ended.text);
    // Out of sight after an action on a row further down. No move if it is in view.
    const still = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    newsRef.current?.scrollIntoView({ block: 'nearest', behavior: still ? 'auto' : 'smooth' });
  }, [ended, uuid, announce]);

  // Kept here: the row is another one after a change of layout, and the history
  // state is emptied at once.
  const [threadFailure, setThreadFailure] = useState(
    () => (state as Partial<JustPublished> | null)?.thread ?? null
  );
  /** The forum to begin with in the dialog that starts a thread; null while closed. */
  const [startIn, setStartIn] = useState<string | null>(null);
  const { discussion } = event;
  // Only the host is told of a thread that is not up.
  const thread = discussion && (discussion.state === 'open' || isHost) ? discussion : null;
  const canStart = thread?.state === 'available';
  if (!canStart && threadFailure) setThreadFailure(null);
  // An event read as if signed out does not tell whether its host can start one.
  const isUnknown = isHost && !event.can_edit && !discussion;
  if (!canStart && !isUnknown && startIn !== null) setStartIn(null);
  const failureText = canStart && threadFailure ? threadFailureText(threadFailure.error) : '';
  useEffect(() => {
    if (failureText) announce(`${THREAD_FAILED}. ${failureText}`);
  }, [failureText, announce]);

  // What opened the dialog can go with what it did: focus goes to what is there
  // instead, or to the news of why not, which comes a moment later.
  const threadRef = useRef<HTMLElement>(null);
  const titleRef = useRef<HTMLHeadingElement>(null);
  const choosing = startIn !== null;
  const choseRef = useRef(false);
  const { news } = host;
  useEffect(() => {
    if (choosing) choseRef.current = true;
    if (choosing || !choseRef.current) return;
    const lost = document.activeElement === document.body;
    const target = threadRef.current ?? newsRef.current ?? (isUnknown ? titleRef.current : null);
    if (lost && !target) return;
    choseRef.current = false;
    if (lost) target?.focus();
  }, [choosing, thread, news, isUnknown]);

  const shownToHostRef = useRef(false);
  useEffect(() => {
    shownToHostRef.current = isHost;
    return () => {
      shownToHostRef.current = false;
    };
  }, [isHost]);

  const [reporting, setReporting] = useState(false);
  const [thanked, setThanked] = useState(false);
  const thanksRef = useRef<HTMLParagraphElement>(null);
  useEffect(() => {
    // The Report button has gone. A member who closed the dialog early may be elsewhere.
    if (thanked && document.activeElement === document.body) {
      thanksRef.current?.focus({ preventScroll: true });
    }
  }, [thanked]);

  const reply = (pressed: Reply) => {
    if (!signedIn) void navigate('/login', { state: { from: { pathname, search } } });
    else if (shown) void replies.send(shown, pressed);
  };

  const page = layout === 'page';
  const Title = page ? 'h1' : 'h2';
  const Heading = page ? 'h2' : 'h3';
  const website = safeExternalUrl(event.external_url);
  const paragraphs = event.description.split(/\n\s*\n/).filter((text) => text.trim());
  const path = `/events/${encodeURIComponent(event.slug)}`;
  // Only a date that was asked for: otherwise the link keeps opening the next one.
  const query = uuid && uuid === dateUuid ? `?date=${encodeURIComponent(uuid)}` : '';
  const people = shown && (
    <Attendees key={uuid} attendees={attendees} count={shown.attending_count} />
  );
  const names = signedIn && !cancelled && people;

  const notice = event.can_edit && (
    <EventPhotoNotice
      slug={event.slug}
      hasPhoto={event.cover_url !== null}
      onSaved={(cover_url) => {
        onEventChange((e) => ({ ...e, cover_url }));
        list?.patchEvent(event.slug, { cover_url });
      }}
    />
  );
  const bar = event.can_edit ? (
    <HostBar
      event={event}
      row={shown}
      over={over}
      isHost={isHost}
      query={query}
      list={list}
      onEventChange={onEventChange}
      onReload={reload}
      host={host}
      newsRef={newsRef}
    />
  ) : (
    // The bar went with the right to manage the event, and this says so.
    host.news && (
      <p
        ref={newsRef}
        tabIndex={-1}
        className="scroll-mt-32 rounded-md border border-line-2 bg-surface-3 p-3 px-4 text-body text-ink focus:outline-none in-[.event-panel]:scroll-mt-12"
      >
        {host.news}
      </p>
    )
  );
  const cover = (
    <EventCover
      event={event}
      iconClassName="h-14 w-14"
      className={`w-full ${page ? 'rounded-lg' : 'rounded-md'} ${
        event.cover_url ? 'aspect-video' : page ? 'h-40' : 'h-32'
      }`}
    />
  );
  const title = (
    <div>
      <Title
        ref={titleRef}
        id="event-title"
        tabIndex={-1}
        className={`gt-h1 text-balance text-ink focus:outline-none [overflow-wrap:anywhere] ${page ? 'md:text-hero' : ''}`}
      >
        {event.title}
      </Title>
      <div className="mt-2 flex flex-wrap items-center gap-x-1.5 text-body text-ink-2">
        <span>{event.category.name}, hosted by</span>
        <MemberName member={event.host} className="font-semibold text-ink" />
      </div>
    </div>
  );
  const facts = <EventFacts event={event} row={shown} whenRef={whenRef} />;
  const card = shown && (
    <ReplyCard
      event={event}
      row={replies.withReply(shown)}
      over={over}
      signedIn={signedIn}
      faces={attendees.people?.slice(0, 3) ?? []}
      people={wide ? undefined : names}
      failure={replies.failureText}
      onReply={reply}
      closedRef={closedRef}
      onRestore={shown.can_restore ? () => host.ask({ act: 'restore', row: shown }) : undefined}
    />
  );
  const talk = thread && (
    <EventDiscussion
      ref={threadRef}
      discussion={thread}
      failure={threadFailure?.error ?? null}
      onStart={() => {
        host.clearNews();
        setStartIn(threadFailure?.forum ?? '');
      }}
    />
  );
  const about = (paragraphs.length > 0 || website) && (
    <section>
      <Heading className="gt-h3 text-ink">About</Heading>
      <div className="mt-2.5 flex max-w-[68ch] flex-col items-start gap-3 text-body-lg leading-relaxed text-ink-2">
        {paragraphs.map((text, i) => (
          <p key={i} className="max-w-full whitespace-pre-line [overflow-wrap:anywhere]">
            {text}
          </p>
        ))}
        {website && <ExternalLink url={website} />}
      </div>
    </section>
  );
  const dates = uuid && (
    <OtherDates
      event={event}
      shown={uuid}
      withReply={replies.withReply}
      onPick={pick}
      onEventChange={onEventChange}
      onRestore={(row) => host.ask({ act: 'restore', row })}
      headingLevel={page ? 2 : 3}
    />
  );
  const actions = (
    <div>
      <EventActions
        calendarUrl={uuid && !closed ? eventsService.calendarUrl(event.slug, uuid) : undefined}
        link={`${window.location.origin}${path}${query}`}
        onReport={signedIn && !isHost && !event.has_reported ? () => setReporting(true) : undefined}
      />
      {thanked && (
        <p ref={thanksRef} tabIndex={-1} className="mt-1 text-body text-ink-2 focus:outline-none">
          Thanks for the report. We’ll take a look.
        </p>
      )}
    </div>
  );
  // Outside the sticky column, which would keep it under the page header.
  const dialogs = (
    <>
      <HostActionDialog event={event} isHost={isHost} host={host} />
      {startIn !== null && (
        <StartThreadDialog
          slug={event.slug}
          forum={startIn}
          onClose={() => setStartIn(null)}
          onStarted={(now) => {
            setStartIn(null);
            // Only this: the answer lists only some of the dates.
            onEventChange((e) => ({ ...e, discussion: now.discussion }));
          }}
          onReload={reload}
          onRefused={(text) => {
            setStartIn(null);
            host.say(text);
          }}
          isShown={() => shownToHostRef.current}
        />
      )}
      <ReportDialog
        open={reporting}
        slug={event.slug}
        onClose={() => setReporting(false)}
        onSent={() => {
          setReporting(false);
          setThanked(true);
          onEventChange((e) => ({ ...e, has_reported: true }));
        }}
        onGone={() => {
          setReporting(false);
          void reload();
        }}
      />
    </>
  );

  if (!wide) {
    return (
      <div className={`flex flex-col ${page ? 'gap-7' : 'gap-6 p-5 pb-10'}`}>
        {notice}
        {page && bar}
        {cover}
        {!page && bar}
        {title}
        <div className="flex flex-col gap-5">
          {facts}
          {card}
          {talk}
        </div>
        {about}
        {dates}
        {actions}
        {dialogs}
      </div>
    );
  }
  return (
    <div className="grid grid-cols-[minmax(0,1fr)_360px] gap-x-10 gap-y-7">
      {(notice || bar) && (
        <div className="col-span-2 flex flex-col gap-4">
          {notice}
          {bar}
        </div>
      )}
      <div className="flex min-w-0 flex-col gap-7">
        {cover}
        {title}
        {about}
        {dates}
      </div>
      <aside
        aria-label="Date, place and replies"
        className="sticky top-24 flex flex-col gap-5 self-start"
      >
        {facts}
        {card}
        {talk}
        {actions}
        {names && (
          <section className="border-t border-line pt-5">
            <Heading className="gt-h3 mb-2 text-ink">
              {over ? 'Who was attending' : 'Who’s attending'}
            </Heading>
            {names}
          </section>
        )}
      </aside>
      {dialogs}
    </div>
  );
}
