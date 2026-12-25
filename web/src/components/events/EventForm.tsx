/**
 * The form an event is published and edited with. It checks what the server would, shows
 * the server's own complaints beside the same inputs, sends once per press and
 * asks before unsaved work is left. With a `draftKey` it also keeps that work as
 * a draft, for a session that ends under it.
 */
import { useEffect, useRef, useState, type FormEvent } from 'react';
import { useNavigate, type NavigateOptions } from 'react-router-dom';
import { CalendarDays } from 'lucide-react';
import EventDraftNotice from './EventDraftNotice';
import { Field, FieldError, Section, Segments, Switch } from './EventFormFields';
import { INPUT } from './fieldStyles';
import EventPhotoField from './EventPhotoField';
import ForumField from './ForumField';
import Button from '../ui/Button';
import DangerDialog from './DangerDialog';
import Chip from '../ui/Chip';
import ConfirmDialog from '../ui/ConfirmDialog';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useIdempotencyKey } from '../../hooks/useIdempotencyKey';
import { useLeaveGuard } from '../../hooks/useLeaveGuard';
import { EventRequestError } from '../../services/eventsService';
import { loadEventDraft, saveEventDraft, settleEventDraft } from '../../utils/eventDraft';
import type { CoverChange } from '../../utils/eventCover';
import { dayName } from '../../utils/eventDates';
import { isUnconfirmed } from '../../utils/eventErrors';
import {
  check,
  isDay,
  lockOf,
  moveStart,
  repeatPreview,
  shownFields,
  stopRepeat,
  toBody,
  type EventFormState,
  type FieldErrors,
  type ScheduleLock,
} from '../../utils/eventForm';
import { ZONE_GROUPS, zoneCity } from '../../utils/eventZones';
import { clearDraft } from '../../utils/forumDrafts';
import type { EventDetail, EventInput, EventOptions } from '../../types/events';

interface EventFormProps {
  initial: EventFormState;
  /** The event being edited, as `initial` was made from it. Without it the form is for a new one. */
  event?: EventDetail;
  /** Hears that the event's dates turned out to be locked when it was saved. */
  onLock?: (lock: ScheduleLock) => void;
  options: EventOptions;
  submitLabel: string;
  /** The button while it is sending. */
  busyLabel: string;
  /** Beside the button. */
  note?: string;
  /**
   * Where to keep a new event's draft. Without it, as when editing, nothing is
   * kept, and a failure never means that a second event could come of it.
   */
  draftKey?: string;
  /**
   * Sends the event and answers where to go next. The photo is the caller's to
   * send. `key` is the same for as long as what is sent of the event is, whatever
   * becomes of `forum`: the slug of the forum to start its thread in, if any.
   */
  onSubmit: (
    body: EventInput,
    photo: CoverChange | null,
    key: string,
    forum?: string
  ) => Promise<{ to: string; state?: NavigateOptions['state'] }>;
  /** What a failure that is about no input says. */
  errorText: (error: unknown) => string;
}

const DAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const NUMBERS = 'One Two Three Four Five Six Seven Eight Nine Ten'.split(' ');

const SCHEDULE = /^(all_day|start_|end_|timezone|repeat|interval|weekdays|until)/;
const PLACE = /^(place|venue_name|address|city|region|country|online_url)/;
const FORUM = /^(thread|forum)$/;
/** Whether an answer about the input `name` still stands once `changed` is another. */
const about = (name: string, changed: string) =>
  name === changed ||
  [SCHEDULE, PLACE, FORUM].some((part) => part.test(name) && part.test(changed));

const countText = (count: number, editing: boolean) => {
  const before = editing ? 'you can save' : 'this can go live';
  return `${NUMBERS[count - 1] ?? count} ${count === 1 ? 'thing needs' : 'things need'} fixing before ${before}.`;
};

/** The inputs an event's dates come from. */
const DATES = [
  'all_day',
  'start_date',
  'start_time',
  'end_date',
  'end_time',
  'timezone',
  'repeats',
  'interval',
  'weekdays',
  'until',
] as const;
/** Those that turning the repeat off can move. */
const SPAN = ['start_date', 'start_time', 'end_date', 'end_time'] as const;
const pick = <K extends keyof EventFormState>(form: EventFormState, names: readonly K[]) =>
  Object.fromEntries(names.map((name) => [name, form[name]])) as Pick<EventFormState, K>;

const LOCKED = {
  cancelled: 'Put the event back on to change its dates.',
  over: 'This event is over, so its dates can’t change.',
};
/** The same, found out only when the edit was refused. */
const LOCKED_SINCE: Record<string, [lock: ScheduleLock, text: string]> = {
  event_cancelled: ['cancelled', 'This event was cancelled while you were editing'],
  event_over: ['over', 'This event ended while you were editing'],
};

/** What the server says is wrong, by input. */
function serverErrors(error: unknown): FieldErrors {
  if (!(error instanceof EventRequestError)) return {};
  const { fields, field, message } = error;
  return Object.keys(fields).length > 0 || !field ? fields : { [field]: message };
}

/** "Online url: Check this value.", for an input that is not on the form. */
function unshownText(name: string, message: string): string {
  if (name === 'non_field_errors') return message;
  const words = name.replace(/[._]/g, ' ');
  return `${words[0].toUpperCase()}${words.slice(1)}: ${message}`;
}

/** What is asked of someone leaving. `unsure`: it may have gone through, but nothing said so. */
function leaveText(editing: boolean, sending: boolean, unsure: boolean) {
  const title =
    sending || unsure ? 'Leave this page?' : `Leave without ${editing ? 'saving' : 'publishing'}?`;
  let message: string;
  if (sending) {
    message = editing
      ? 'Your changes are still being saved, and they may go through after you leave.'
      : 'Your event is still being published, and it may go live after you leave.';
  } else if (unsure) {
    message = editing
      ? 'We couldn’t confirm that your changes were saved, and some may already show on the event. What you’ve changed here since will be lost.'
      : 'We couldn’t confirm that your event was published, and it may already be live. What you’ve filled in here will be lost.';
  } else {
    message = editing
      ? 'What you’ve changed won’t be saved.'
      : 'What you’ve filled in will be lost.';
  }
  return { title, message };
}

export default function EventForm({
  initial,
  event,
  onLock,
  options,
  submitLabel,
  busyLabel,
  note,
  draftKey,
  onSubmit,
  errorText,
}: EventFormProps) {
  const announce = useAnnounce();
  const navigate = useNavigate();
  const [start] = useState(initial);
  const [draft] = useState(() => (draftKey ? loadEventDraft(draftKey) : null));
  const [opened] = useState(draft?.form ?? start);
  const [form, setForm] = useState(opened);
  const [photo, setPhoto] = useState<CoverChange | null>(null);
  const [restored, setRestored] = useState(draft !== null);
  const [photoLost, setPhotoLost] = useState(draft?.photo ?? false);
  const [lock, setLock] = useState(() => (event ? lockOf(event) : null));
  /** The last event that may be live although nothing said so. */
  const [sent, setSent] = useState(draft?.sent ?? null);
  const keys = useIdempotencyKey();
  /** The inputs found wrong at the last press: others wait for the next one. */
  const [flagged, setFlagged] = useState<string[]>([]);
  const [refused, setRefused] = useState<FieldErrors>({});
  const [failure, setFailure] = useState('');
  const [sending, setSending] = useState(false);
  // State is a render late for the second of two quick presses.
  const sendingRef = useRef(false);
  const formRef = useRef<HTMLFormElement>(null);
  const summaryRef = useRef<HTMLDivElement>(null);
  const lastStartRef = useRef(opened.start_date);
  const mountedRef = useRef(false);
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const filled = JSON.stringify(form) !== JSON.stringify(start);
  /** An edit may have been saved although nothing said so. */
  const [unsure, setUnsure] = useState(false);
  const guard = useLeaveGuard(photo !== null || filled || unsure);

  // Published or left: what this form still holds is not to be kept again.
  const doneRef = useRef(false);
  const hasPhoto = photo !== null || photoLost;
  useEffect(() => {
    if (!draftKey || doneRef.current) return;
    if (filled) saveEventDraft(draftKey, { form, photo: hasPhoto, sent });
    else clearDraft(draftKey);
  }, [draftKey, filled, form, hasPhoto, sent]);
  const leave = () => {
    doneRef.current = true;
    if (draftKey) clearDraft(draftKey);
    guard.leave();
  };

  const [confirmingStartOver, setConfirmingStartOver] = useState(false);
  const [startedOver, setStartedOver] = useState(false);
  const startOver = () => {
    setConfirmingStartOver(false);
    setForm(start);
    lastStartRef.current = start.start_date;
    setPhoto(null);
    setPhotoLost(false);
    setSent(null);
    setFlagged([]);
    setRefused({});
    setFailure('');
    setRestored(false);
    setStartedOver(true);
  };
  // The pressed button went with the notice.
  useEffect(() => {
    if (startedOver) formRef.current?.querySelector<HTMLElement>('[data-field="title"]')?.focus();
  }, [startedOver]);

  /** What is being sent is not to be changed under way. */
  const change = (patch: Partial<EventFormState>) => {
    if (sending) return;
    setForm((now) => ({ ...now, ...patch }));
    const changed = Object.keys(patch);
    setRefused((now) =>
      Object.fromEntries(
        Object.entries(now).filter(([name]) => !changed.some((key) => about(name, key)))
      )
    );
  };

  const local = check(form);
  // Nothing the host could do about those that are locked.
  if (lock) for (const name of Object.keys(local)) if (SCHEDULE.test(name)) delete local[name];
  const errors: FieldErrors = { ...refused };
  for (const name of flagged) if (local[name]) errors[name] = local[name];
  const onForm = shownFields(form);
  const unshown = Object.keys(errors).filter((name) => !onForm.includes(name));
  const count = Object.keys(errors).length;

  /** Says how many are wrong and goes to the first of them. */
  const [toFirst, setToFirst] = useState<string[] | null>(null);
  useEffect(() => {
    if (!toFirst) return;
    const first = shownFields(form).find((name) => toFirst.includes(name));
    // The forum picker is disabled while it has nothing to pick from.
    const target =
      first &&
      formRef.current?.querySelector<HTMLElement>(`[data-field="${first}"]:not(:disabled)`);
    (target || summaryRef.current)?.focus();
    announce(countText(toFirst.length, !!event), 'assertive');
    setToFirst(null);
  }, [toFirst, form, event, announce]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (sendingRef.current) return;
    setFailure('');
    setRefused({});
    const wrong = Object.keys(local);
    setFlagged(wrong);
    if (wrong.length > 0) {
      setToFirst(wrong);
      return;
    }
    const body = toBody(form);
    // Without the forum: with another one, the same event must keep its key, or a
    // retry after a lost answer would publish it twice.
    const fingerprint = JSON.stringify(body);
    // One that may be live keeps its key, even after others were tried.
    const key = sent?.fingerprint === fingerprint ? sent.key : keys.keyFor(fingerprint);
    sendingRef.current = true;
    setSending(true);
    // Kept before the answer: the session can end while it is awaited.
    if (draftKey) setSent({ fingerprint, key });
    try {
      const { to, state } = await onSubmit(body, photo, key, form.thread ? form.forum : undefined);
      doneRef.current = true;
      if (draftKey) settleEventDraft(draftKey, key, { published: true });
      // Someone who chose to leave meanwhile is not brought back.
      if (!mountedRef.current) return;
      guard.release();
      void navigate(to, { replace: true, state });
    } catch (error) {
      if (draftKey && !isUnconfirmed(error)) {
        // Refused for what it says, it is not live. Any other refusal, such as
        // too many requests or of the forum, comes before the server looks for an
        // earlier one.
        const settled =
          sent?.fingerprint === fingerprint &&
          error instanceof EventRequestError &&
          error.status === 400 &&
          !('forum' in error.fields);
        const unanswered = settled ? null : sent;
        setSent(unanswered);
        settleEventDraft(draftKey, key, { sent: unanswered });
      }
      sendingRef.current = false;
      setSending(false);
      if (event && isUnconfirmed(error)) setUnsure(true);
      const since = error instanceof EventRequestError && LOCKED_SINCE[error.code ?? ''];
      if (event && since) {
        const [now, what] = since;
        setLock(now);
        onLock?.(now);
        setForm((form) => ({ ...form, ...pick(start, DATES) }));
        lastStartRef.current = start.start_date;
        const others = { ...form, ...pick(start, DATES) };
        const kept = photo !== null || JSON.stringify(others) !== JSON.stringify(start);
        const text = `${what}, so its dates can’t change. ${
          kept
            ? 'Your other changes are still here: save again to keep them.'
            : 'They’re back as they were.'
        }`;
        setFailure(text);
        announce(text, 'assertive');
        return;
      }
      const found = serverErrors(error);
      setRefused(found);
      if (Object.keys(found).length > 0) setToFirst(Object.keys(found));
      else {
        const text = errorText(error);
        setFailure(text);
        announce(text, 'assertive');
      }
    }
  };

  /** What every input has in common. `hint` says that it has one. */
  const input = (name: string, hint = false, id = `event-${name}`) => ({
    id: `event-${name}`,
    'data-field': name,
    'aria-invalid': errors[name] ? true : undefined,
    'aria-describedby':
      [hint && `${id}-hint`, errors[name] && `${id}-error`].filter(Boolean).join(' ') || undefined,
    className: `${INPUT} ${errors[name] ? 'border-error' : 'border-line-2'}`,
  });
  const text = (
    name: 'title' | 'venue_name' | 'address' | 'city' | 'online_url' | 'external_url',
    hint = false
  ) => ({
    ...input(name, hint),
    value: form[name],
    onChange: (e: { target: { value: string } }) => change({ [name]: e.target.value }),
  });

  const setStart = (day: string) => {
    if (sending) return;
    const { start_date, end_date, weekdays } = moveStart(form, day, lastStartRef.current);
    if (isDay(day)) lastStartRef.current = day;
    change({ start_date, end_date, weekdays });
  };
  const toggleDay = (day: number) =>
    change({
      weekdays: form.weekdays.includes(day)
        ? form.weekdays.filter((one) => one !== day)
        : [...form.weekdays, day],
    });

  /** The form before and after its repeat was turned off, to turn it back on. */
  const stoppedRef = useRef<{ before: EventFormState; after: EventFormState } | null>(null);
  const [stopping, setStopping] = useState(false);
  const stopped = stopRepeat(form, start, event?.next_date ?? null);
  const stop = () => {
    setStopping(false);
    if (sending) return;
    stoppedRef.current = { before: form, after: stopped };
    if (isDay(stopped.start_date)) lastStartRef.current = stopped.start_date;
    change({ repeats: false, ...pick(stopped, SPAN) });
  };
  const setRepeats = (repeats: boolean) => {
    if (sending) return;
    if (!event?.repeat) change({ repeats });
    else if (!repeats && event.next_date && event.upcoming_dates_count > 1) setStopping(true);
    else if (!repeats) stop();
    else {
      const { before, after } = stoppedRef.current ?? {};
      // Dates put in since stay.
      const back = before && after && SPAN.every((name) => form[name] === after[name]);
      if (back) lastStartRef.current = before.start_date;
      change({ repeats, ...(back ? pick(before, SPAN) : {}) });
    }
  };

  const setThread = (thread: boolean) => {
    if (sending) return;
    change({ thread });
    // Turned back on, the picker is a new question.
    setFlagged((now) => now.filter((name) => name !== 'forum'));
  };

  const unlisted = [...new Set([start.timezone, opened.timezone])].filter(
    (zone) => zone && !ZONE_GROUPS.some(([, zones]) => zones.some(([id]) => id === zone))
  );
  const regions = options.countries.find(({ code }) => code === form.country)?.regions ?? [];
  const preview = repeatPreview(form);

  /** A date and, unless it lasts all day, a time. Both of their errors go below. */
  const moment = (which: 'start' | 'end', label: string) => {
    const [date, time] = [`${which}_date`, `${which}_time`] as const;
    return (
      <div className="min-w-0">
        <label htmlFor={`event-${date}`} className="mb-1.5 block text-body font-semibold text-ink">
          {label}
        </label>
        <div className="flex gap-2">
          <input
            {...input(date)}
            type="date"
            value={form[date]}
            onChange={(e) =>
              which === 'start' ? setStart(e.target.value) : change({ end_date: e.target.value })
            }
          />
          {!form.all_day && (
            <div className="w-[8.5rem] flex-none">
              <input
                {...input(time)}
                type="time"
                aria-label={which === 'start' ? 'Start time' : 'End time'}
                value={form[time]}
                onChange={(e) => change({ [time]: e.target.value })}
              />
            </div>
          )}
        </div>
        <FieldError id={`event-${date}`} error={errors[date]} />
        {!form.all_day && <FieldError id={`event-${time}`} error={errors[time]} />}
      </div>
    );
  };

  const link = (label: string, name: 'online_url' | 'external_url', hint: string) => (
    <Field id={`event-${name}`} label={label} hint={hint} error={errors[name]}>
      <input
        {...text(name, true)}
        type="text"
        inputMode="url"
        autoCapitalize="none"
        spellCheck={false}
        placeholder="https://"
      />
    </Field>
  );

  const leaving = leaveText(!!event, sending, event ? unsure : sent !== null);

  return (
    <div className="mt-7 grid gap-x-10 gap-y-7 lg:grid-cols-[320px_minmax(0,1fr)]">
      <EventPhotoField
        photo={photo}
        saved={event?.cover_url}
        onChange={(change) => {
          if (sending) return;
          setPhoto(change);
          if (change) setPhotoLost(false);
        }}
      />
      <form
        ref={formRef}
        noValidate
        onSubmit={(e) => void submit(e)}
        className="@container flex min-w-0 flex-col gap-7"
      >
        {restored && (
          <EventDraftNotice
            photoLost={photoLost}
            unconfirmed={sent !== null && !failure && !sending}
            disabled={sending}
            onStartOver={() => setConfirmingStartOver(true)}
          />
        )}
        {count > 0 && (
          <div
            ref={summaryRef}
            tabIndex={-1}
            className="scroll-mt-32 rounded-md border border-error/35 bg-error/8 px-4 py-3 text-body font-medium text-ink focus:outline-none"
          >
            <p>{countText(count, !!event)}</p>
            {unshown.map((name) => (
              <p key={name} className="mt-1">
                {unshownText(name, errors[name])}
              </p>
            ))}
          </div>
        )}

        <div className="flex flex-col gap-5">
          <Field id="event-title" label="Name" error={errors.title}>
            <input
              {...text('title')}
              type="text"
              maxLength={120}
              autoComplete="off"
              placeholder="What’s it called?"
              className={`${input('title').className} text-lead! font-semibold`}
            />
          </Field>
          <div
            role="group"
            aria-label="Category"
            aria-describedby={errors.category ? 'event-category-error' : undefined}
          >
            <span className="mb-1.5 block text-body font-semibold text-ink" aria-hidden="true">
              Category
            </span>
            <div className="flex flex-wrap gap-2">
              {options.categories.map(({ slug, name }, i) => (
                <Chip
                  key={slug}
                  active={slug === form.category}
                  onClick={() => change({ category: slug })}
                  data-field={i === 0 ? 'category' : undefined}
                  className="min-h-11 scroll-mt-32"
                >
                  {name}
                </Chip>
              ))}
            </div>
            <FieldError id="event-category" error={errors.category} />
          </div>
        </div>

        <Section title="When">
          {lock && (
            <p id="event-lock" className="text-body font-medium text-ink">
              {LOCKED[lock]}
            </p>
          )}
          <fieldset
            disabled={lock !== null}
            aria-describedby={lock ? 'event-lock' : undefined}
            className="flex min-w-0 flex-col gap-4"
          >
            <legend className="sr-only">Dates and times</legend>
            <div>
              <Switch
                id="all_day"
                label="All day"
                hint="For sales and events without set hours"
                on={form.all_day}
                onChange={(all_day) => change({ all_day })}
                error={errors.all_day}
              />
              <FieldError id="all_day" error={errors.all_day} />
            </div>
            <div className="grid gap-4 @xl:grid-cols-2">
              {moment('start', form.repeats ? 'First date' : 'Starts')}
              {moment('end', 'Ends')}
            </div>
            <Field id="event-timezone" label="Time zone" error={errors.timezone}>
              <select
                {...input('timezone')}
                value={form.timezone}
                onChange={(e) => change({ timezone: e.target.value })}
              >
                {(!start.timezone || !form.timezone) && <option value="">Pick a time zone</option>}
                {unlisted.map((zone) => (
                  <option key={zone} value={zone}>
                    {zoneCity(zone)}
                  </option>
                ))}
                {ZONE_GROUPS.map(([country, zones]) => (
                  <optgroup key={country} label={country}>
                    {zones.map(([id, label]) => (
                      <option key={id} value={id}>
                        {label}
                      </option>
                    ))}
                  </optgroup>
                ))}
              </select>
            </Field>
            <Switch
              id="repeats"
              label="Repeats"
              hint="For weekly markets and regular events"
              on={form.repeats}
              onChange={setRepeats}
            />
            {form.repeats && (
              // Outlined, not filled: on any lighter fill, dark error text is under 4.5:1.
              <div className="flex flex-col gap-4 rounded-md border border-line-2 p-[15px]">
                <div className="grid gap-4 @lg:grid-cols-2">
                  <Field
                    id="event-repeat.interval"
                    label="How often"
                    error={errors['repeat.interval']}
                  >
                    <select
                      {...input('repeat.interval')}
                      value={form.interval}
                      onChange={(e) => change({ interval: Number(e.target.value) })}
                    >
                      <option value={1}>Every week</option>
                      <option value={2}>Every two weeks</option>
                    </select>
                  </Field>
                  <Field
                    id="event-repeat.until"
                    label="Last date"
                    hint="Up to 12 months ahead"
                    error={errors['repeat.until']}
                  >
                    <input
                      {...input('repeat.until', true)}
                      type="date"
                      value={form.until}
                      onChange={(e) => change({ until: e.target.value })}
                    />
                  </Field>
                </div>
                <div
                  role="group"
                  aria-label="On these days"
                  aria-describedby={
                    errors['repeat.weekdays'] ? 'event-repeat.weekdays-error' : undefined
                  }
                >
                  <div className="grid grid-cols-7 gap-1.5 max-sm:-mx-2 max-sm:gap-[3px] sm:max-w-md @max-[343px]:mx-0 @max-[343px]:grid-cols-4 @max-[343px]:gap-1.5">
                    {DAYS.map((name, day) => {
                      const on = form.weekdays.includes(day);
                      return (
                        <button
                          key={name}
                          type="button"
                          aria-label={name}
                          aria-pressed={on}
                          data-field={day === 0 ? 'repeat.weekdays' : undefined}
                          onClick={() => toggleDay(day)}
                          className={`min-h-11 scroll-mt-32 rounded-sm text-body-sm font-semibold disabled:pointer-events-none disabled:opacity-60 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary ${
                            on
                              ? 'canopy-cta'
                              : 'border border-line-2 bg-surface-2 text-ink-2 hover:text-ink'
                          }`}
                        >
                          {name.slice(0, 3)}
                        </button>
                      );
                    })}
                  </div>
                  <FieldError id="event-repeat.weekdays" error={errors['repeat.weekdays']} />
                </div>
                {preview && (
                  <p className="flex items-start gap-2 text-body text-ink-2">
                    <CalendarDays
                      className="mt-0.5 h-4 w-4 flex-none text-secondary"
                      aria-hidden="true"
                    />
                    <span>{preview}. People reply to each date separately.</span>
                  </p>
                )}
              </div>
            )}
          </fieldset>
        </Section>

        <Section title="Where">
          <Segments
            label="Where"
            options={[
              ['in_person', 'In person'],
              ['online', 'Online'],
            ]}
            value={form.place}
            onChange={(place) => change({ place })}
          />
          {form.place === 'in_person' && (
            <>
              <Field id="event-venue_name" label="Venue" error={errors.venue_name}>
                <input {...text('venue_name')} type="text" maxLength={120} />
              </Field>
              <Field
                id="event-address"
                label="Street address"
                hint="This is public. Use a venue address, not your home."
                error={errors.address}
              >
                <input {...text('address', true)} type="text" maxLength={200} />
              </Field>
              <div className="grid gap-4 @lg:grid-cols-3">
                <Field id="event-city" label="City" error={errors.city}>
                  <input {...text('city')} type="text" maxLength={80} />
                </Field>
                <Field id="event-region" label="Province or state" error={errors.region}>
                  <select
                    {...input('region')}
                    value={form.region}
                    onChange={(e) => change({ region: e.target.value })}
                  >
                    <option value="">{form.country ? 'Pick one' : 'Pick a country first'}</option>
                    {regions.map(({ code, name }) => (
                      <option key={code} value={code}>
                        {name}
                      </option>
                    ))}
                  </select>
                </Field>
                <Field id="event-country" label="Country" error={errors.country}>
                  <select
                    {...input('country')}
                    value={form.country}
                    onChange={(e) => change({ country: e.target.value, region: '' })}
                  >
                    {!form.country && <option value="">Pick one</option>}
                    {options.countries.map(({ code, name }) => (
                      <option key={code} value={code}>
                        {name}
                      </option>
                    ))}
                  </select>
                </Field>
              </div>
            </>
          )}
          {(form.place === 'online' || form.also_online) &&
            link('Link to join', 'online_url', 'Anyone who opens the event can see this link.')}
        </Section>

        <Section title="Details">
          <Field id="event-description" label="Description" error={errors.description}>
            <textarea
              {...input('description')}
              rows={6}
              maxLength={10000}
              placeholder="What will people find there?"
              value={form.description}
              onChange={(e) => change({ description: e.target.value })}
            />
          </Field>
          {link('Website or store page', 'external_url', 'Optional')}
        </Section>

        {!event && (
          <Section title="Forum">
            <Switch
              id="thread"
              label="Create forum thread"
              hint="A place to talk about the event. It shows the event with its reply buttons."
              on={form.thread}
              onChange={setThread}
            />
            {form.thread && (
              <>
                <ForumField
                  id="event-forum"
                  value={form.forum}
                  onChange={(forum) => change({ forum })}
                  error={errors.forum}
                />
                <p className="-mt-1.5 text-body-sm text-ink-3">
                  The thread opens with your event’s name and description.
                </p>
              </>
            )}
          </Section>
        )}

        <div className="border-t border-line pt-6">
          {failure && (
            <p className="mb-4 rounded-md border border-error/35 bg-error/8 px-4 py-3 text-body font-medium text-ink">
              {failure}
            </p>
          )}
          <div className="flex flex-wrap items-center gap-3">
            <Button
              type="submit"
              size="lg"
              className="min-h-12 max-sm:w-full"
              loading={sending}
              loadingText={busyLabel}
            >
              {submitLabel}
            </Button>
            {note && <p className="text-body-sm text-ink-3">{note}</p>}
          </div>
        </div>
      </form>

      <ConfirmDialog
        open={guard.asking}
        title={leaving.title}
        message={leaving.message}
        confirmLabel="Leave"
        cancelLabel="Keep editing"
        onConfirm={leave}
        onCancel={guard.stay}
      />
      {stopping && (
        <DangerDialog
          title="Turn off repeating?"
          confirmLabel="Turn off"
          cancelLabel="Keep repeating"
          onConfirm={stop}
          onClose={() => setStopping(false)}
        >
          Only {isDay(stopped.start_date) ? dayName(stopped.start_date, 'short') : 'the first date'}{' '}
          stays on. When you save, the later dates come off the calendar and anyone attending them
          is told they’re cancelled.
        </DangerDialog>
      )}
      <ConfirmDialog
        open={confirmingStartOver}
        title="Start over?"
        message={
          sent
            ? 'Your event may already be live, and starting over doesn’t remove it. What you’ve filled in here will be cleared.'
            : 'What you’ve filled in will be cleared.'
        }
        confirmLabel="Start over"
        cancelLabel="Keep it"
        onConfirm={startOver}
        onCancel={() => setConfirmingStartOver(false)}
      />
    </div>
  );
}
