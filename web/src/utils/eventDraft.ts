/**
 * What a host has filled in, kept in this tab until it is published or given up,
 * so a session that ends under the form does not take it. It is stored with the
 * forum's drafts and goes with them: on logout and when another account signs in.
 */
import { emptyForm, type EventFormState } from './eventForm';
import { clearDraft, loadDraft, saveDraft } from './forumDrafts';

/** An event sent without an answer. The same content must go with the same key. */
export interface SentEvent {
  fingerprint: string;
  key: string;
}

export interface EventDraft {
  form: EventFormState;
  /** Whether it had a photo, which cannot be kept. */
  photo: boolean;
  /** The last event that may be live although nothing said so. */
  sent: SentEvent | null;
}

type Fields = Record<string, unknown>;
const isObject = (value: unknown): value is Fields => typeof value === 'object' && value !== null;

function isForm(value: unknown): value is EventFormState {
  if (!isObject(value)) return false;
  const { weekdays, interval, place } = value;
  return (
    Object.entries(emptyForm(new Date(), '')).every(
      ([name, sample]) => typeof value[name] === typeof sample
    ) &&
    Array.isArray(weekdays) &&
    weekdays.every((day) => Number.isInteger(day) && day >= 0 && day <= 6) &&
    (interval === 1 || interval === 2) &&
    (place === 'in_person' || place === 'online')
  );
}

/** A draft kept before the form had these fields opens with them as they start. */
function withNewFields(form: unknown): unknown {
  if (!isObject(form)) return form;
  const { thread, forum } = emptyForm(new Date(), '');
  // Last, as in `emptyForm`: whether a form is changed is told by its order too.
  return { ...form, thread: form.thread ?? thread, forum: form.forum ?? forum };
}

const isSent = (value: unknown): value is SentEvent =>
  isObject(value) && typeof value.fingerprint === 'string' && typeof value.key === 'string';

/** Null if there is none, or none that this version of the form can read. */
export function loadEventDraft(storageKey: string): EventDraft | null {
  let stored: unknown;
  try {
    stored = JSON.parse(loadDraft(storageKey) ?? 'null');
  } catch {
    return null;
  }
  if (!isObject(stored)) return null;
  const form = withNewFields(stored.form);
  if (!isForm(form)) return null;
  const { photo, sent } = stored;
  return { form, photo: photo === true, sent: isSent(sent) ? sent : null };
}

export const saveEventDraft = (storageKey: string, draft: EventDraft) =>
  saveDraft(storageKey, JSON.stringify(draft));

/**
 * The answer to the event sent with `key`: published, or what is still
 * unanswered. It may come after the form has gone, so it changes that event's
 * draft only, and never brings back one that was cleared.
 */
export function settleEventDraft(
  storageKey: string,
  key: string,
  outcome: { published: true } | { sent: SentEvent | null }
) {
  const draft = loadEventDraft(storageKey);
  if (draft?.sent?.key !== key) return;
  if ('published' in outcome) clearDraft(storageKey);
  else saveEventDraft(storageKey, { ...draft, sent: outcome.sent });
}
