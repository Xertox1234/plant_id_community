/**
 * The form an event is published with. It checks what the server would, shows
 * the server's own complaints beside the same inputs, sends once per press and
 * asks before unsaved work is left.
 */
import { useEffect, useRef, useState, type FormEvent } from 'react';
import { useNavigate, type NavigateOptions } from 'react-router-dom';
import { CalendarDays } from 'lucide-react';
import { Field, FieldError, Section, Segments, Switch } from './EventFormFields';
import EventPhotoField from './EventPhotoField';
import Button from '../ui/Button';
import Chip from '../ui/Chip';
import ConfirmDialog from '../ui/ConfirmDialog';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useLeaveGuard } from '../../hooks/useLeaveGuard';
import { EventRequestError } from '../../services/eventsService';
import {
  check,
  isDay,
  moveStart,
  repeatPreview,
  shownFields,
  toBody,
  type EventFormState,
  type FieldErrors,
} from '../../utils/eventForm';
import { ZONE_GROUPS, zoneCity } from '../../utils/eventZones';
import type { EventInput, EventOptions } from '../../types/events';

interface EventFormProps {
  initial: EventFormState;
  options: EventOptions;
  submitLabel: string;
  /** The button while it is sending. */
  busyLabel: string;
  /** Beside the button. */
  note?: string;
  /** Sends the event and answers where to go next. The photo is the caller's to send. */
  onSubmit: (
    body: EventInput,
    photo: File | null
  ) => Promise<{ to: string; state?: NavigateOptions['state'] }>;
  /** What a failure that is about no input says. */
  errorText: (error: unknown) => string;
}

const INPUT =
  'min-h-11 w-full min-w-0 scroll-mt-32 rounded-sm border bg-surface-2/60 px-3 py-2 text-body-lg text-ink placeholder:text-ink-3 focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30 max-sm:text-base dark:scheme-dark';
const DAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const NUMBERS = 'One Two Three Four Five Six Seven Eight Nine Ten'.split(' ');

const SCHEDULE = /^(all_day|start_|end_|timezone|repeat|interval|weekdays|until)/;
const PLACE = /^(place|venue_name|address|city|region|country|online_url)/;
/** Whether an answer about the input `name` still stands once `changed` is another. */
const about = (name: string, changed: string) =>
  name === changed || [SCHEDULE, PLACE].some((part) => part.test(name) && part.test(changed));

const countText = (count: number) =>
  `${NUMBERS[count - 1] ?? count} ${count === 1 ? 'thing needs' : 'things need'} fixing before this can go live.`;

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

export default function EventForm({
  initial,
  options,
  submitLabel,
  busyLabel,
  note,
  onSubmit,
  errorText,
}: EventFormProps) {
  const announce = useAnnounce();
  const navigate = useNavigate();
  const [start] = useState(initial);
  const [form, setForm] = useState(start);
  const [photo, setPhoto] = useState<File | null>(null);
  /** The inputs found wrong at the last press: others wait for the next one. */
  const [flagged, setFlagged] = useState<string[]>([]);
  const [refused, setRefused] = useState<FieldErrors>({});
  const [failure, setFailure] = useState('');
  const [sending, setSending] = useState(false);
  // State is a render late for the second of two quick presses.
  const sendingRef = useRef(false);
  const formRef = useRef<HTMLFormElement>(null);
  const summaryRef = useRef<HTMLDivElement>(null);
  const lastStartRef = useRef(start.start_date);
  const mountedRef = useRef(false);
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const dirty = photo !== null || JSON.stringify(form) !== JSON.stringify(start);
  const guard = useLeaveGuard(dirty);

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
    const target = first && formRef.current?.querySelector<HTMLElement>(`[data-field="${first}"]`);
    (target || summaryRef.current)?.focus();
    announce(countText(toFirst.length), 'assertive');
    setToFirst(null);
  }, [toFirst, form, announce]);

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
    sendingRef.current = true;
    setSending(true);
    try {
      const { to, state } = await onSubmit(toBody(form), photo);
      // Someone who chose to leave meanwhile is not brought back.
      if (!mountedRef.current) return;
      guard.release();
      void navigate(to, { replace: true, state });
    } catch (error) {
      sendingRef.current = false;
      setSending(false);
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

  const listed = ZONE_GROUPS.some(([, zones]) => zones.some(([id]) => id === start.timezone));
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
        maxLength={500}
        placeholder="https://"
      />
    </Field>
  );

  return (
    <div className="mt-7 grid gap-x-10 gap-y-7 lg:grid-cols-[320px_minmax(0,1fr)]">
      <EventPhotoField
        photo={photo}
        onChange={(file) => {
          if (!sending) setPhoto(file);
        }}
      />
      <form
        ref={formRef}
        noValidate
        onSubmit={(e) => void submit(e)}
        className="@container flex min-w-0 flex-col gap-7"
      >
        {count > 0 && (
          <div
            ref={summaryRef}
            tabIndex={-1}
            className="scroll-mt-32 rounded-md border border-error/35 bg-error/8 px-4 py-3 text-body font-medium text-error focus:outline-none"
          >
            <p>{countText(count)}</p>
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
          <Switch
            id="all_day"
            label="All day"
            hint="For sales and events without set hours"
            on={form.all_day}
            onChange={(all_day) => change({ all_day })}
          />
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
              {!start.timezone && <option value="">Pick a time zone</option>}
              {start.timezone && !listed && (
                <option value={start.timezone}>{zoneCity(start.timezone)}</option>
              )}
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
            onChange={(repeats) => change({ repeats })}
          />
          {form.repeats && (
            <div className="flex flex-col gap-4 rounded-md bg-surface-3/70 p-4">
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
                <div className="grid grid-cols-7 gap-1.5 max-sm:-mx-2 max-sm:gap-[3px] sm:max-w-md">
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
                        className={`min-h-11 scroll-mt-32 rounded-sm text-body-sm font-semibold focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary ${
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
                    <option value="">Pick one</option>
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

        <div className="border-t border-line pt-6">
          {failure && (
            <p className="mb-4 rounded-md border border-error/35 bg-error/8 px-4 py-3 text-body font-medium text-error">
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
        title={sending ? 'Leave this page?' : 'Leave without publishing?'}
        message={
          sending
            ? 'Your event is still being published, and it may go live after you leave.'
            : 'What you’ve filled in will be lost.'
        }
        confirmLabel="Leave"
        cancelLabel="Keep editing"
        onConfirm={guard.leave}
        onCancel={guard.stay}
      />
    </div>
  );
}
