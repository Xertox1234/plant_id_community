import { beforeEach, expect, it } from 'vitest';
import { loadEventDraft, saveEventDraft, settleEventDraft } from './eventDraft';
import { emptyForm } from './eventForm';
import { clearAllDrafts, draftKey } from './forumDrafts';

const KEY = draftKey('event', '7');
const form = {
  ...emptyForm(new Date('2026-12-24T18:00:00Z'), 'America/Los_Angeles'),
  title: 'Swap',
};
const draft = { form, photo: true, sent: { fingerprint: '{}', key: 'k1' } };
beforeEach(() => sessionStorage.clear());

it('comes back as it was kept, and goes with the forum’s drafts', () => {
  saveEventDraft(KEY, draft);
  expect(loadEventDraft(KEY)).toEqual(draft);
  clearAllDrafts();
  expect(loadEventDraft(KEY)).toBeNull();
});

it('is none if this form cannot show it', () => {
  const broken = [
    '{',
    '7',
    '[]',
    '{}',
    { form: { ...form, title: 7 } },
    { form: { ...form, weekdays: [9] } },
  ];
  for (const stored of [
    ...broken,
    { form: { ...form, place: 'moon' } },
    { form: { title: 'x' } },
  ]) {
    sessionStorage.setItem(KEY, typeof stored === 'string' ? stored : JSON.stringify(stored));
    expect(loadEventDraft(KEY)).toBeNull();
  }
  sessionStorage.setItem(KEY, JSON.stringify({ form, sent: { key: 7 } }));
  expect(loadEventDraft(KEY)).toEqual({ form, photo: false, sent: null });
});

it('an answer settles the draft of its own event only', () => {
  saveEventDraft(KEY, draft);
  settleEventDraft(KEY, 'another', { published: true });
  expect(loadEventDraft(KEY)).toEqual(draft);
  settleEventDraft(KEY, 'k1', { sent: null });
  expect(loadEventDraft(KEY)).toEqual({ ...draft, sent: null });
  settleEventDraft(KEY, 'k1', { published: true });
  expect(loadEventDraft(KEY)).not.toBeNull();
});

it('one kept before the form had a forum thread opens with the thread off', () => {
  const { thread, forum, ...old } = form;
  expect([thread, forum]).toEqual([false, '']);
  sessionStorage.setItem(KEY, JSON.stringify({ ...draft, form: old }));
  const loaded = loadEventDraft(KEY);
  expect(loaded).toEqual(draft);
  // In the form's own order: whether it is changed is told by comparing it as text.
  expect(JSON.stringify(loaded?.form)).toBe(JSON.stringify(form));
  sessionStorage.setItem(KEY, JSON.stringify({ form: { ...form, thread: 'yes' } }));
  expect(loadEventDraft(KEY)).toBeNull();
});
