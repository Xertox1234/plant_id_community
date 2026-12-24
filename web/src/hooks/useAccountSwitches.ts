import {
  useEffect,
  useRef,
  useState,
  type ChangeEvent,
  type Dispatch,
  type SetStateAction,
} from 'react';
import { updateProfile } from '../services/profileService';
import type { AccountSwitch, AccountUpdate, UserProfile } from '../types/auth';
import { httpStatusOf } from '../utils/httpError';
import { logger } from '../utils/logger';

/** A switch save refused by the shared 30/h `profile_updates` throttle (owner
 * decision 2026-10-12, todo 651); the mobile app shows the same words. */
const ACCOUNT_SWITCH_THROTTLED = 'Too many changes. Try again in a few minutes.';

/** The switch's stored value, or `undefined` when the backend did not send
 * it (deploy skew): such a switch is not rendered, never guessed. */
export function switchValue(profile: UserProfile, field: AccountSwitch): boolean | undefined {
  const value: unknown = profile[field];
  return typeof value === 'boolean' ? value : undefined;
}

export type SaveAccount = (changes: AccountUpdate) => Promise<UserProfile>;

/**
 * `updateProfile`, one request at a time. The server writes the whole account
 * row on every save, so two at once could each store the other's old value.
 */
export function useQueuedAccountSave(): SaveAccount {
  const last = useRef<Promise<unknown>>(Promise.resolve());
  return (changes) => {
    const save = last.current.then(() => updateProfile(changes));
    last.current = save.catch(() => undefined);
    return save;
  };
}

/**
 * Saving for one Settings section of account switches: optimistic, back to the
 * saved value on failure, with the outcome to show in the section's live region.
 */
export function useAccountSwitches(
  profile: UserProfile | null,
  setProfile: Dispatch<SetStateAction<UserProfile | null>>,
  save: SaveAccount
) {
  const [saving, setSaving] = useState(false);
  const sectionRef = useRef<HTMLElement>(null);
  const lastToggledRef = useRef<HTMLInputElement | null>(null);
  const [refocusRequest, setRefocusRequest] = useState(0);
  useEffect(() => {
    // The grid's guard: refocus the toggled switch only if focus fell to
    // <body> or stayed in this section while the save was in flight.
    if (refocusRequest === 0) return;
    const active = document.activeElement;
    const strayed =
      active !== null && active !== document.body && !sectionRef.current?.contains(active);
    if (!strayed) lastToggledRef.current?.focus();
  }, [refocusRequest]);
  const [notice, setNotice] = useState<{ text: string; tone: 'saved' | 'error' } | null>(null);

  const toggle = async (event: ChangeEvent<HTMLInputElement>, field: AccountSwitch) => {
    if (saving || !profile) return;
    const previous = switchValue(profile, field);
    if (previous === undefined) return;
    lastToggledRef.current = event.currentTarget;
    const next = !previous;
    setNotice(null);
    setSaving(true);
    // Optimistic, then the server's answer; the last SAVED value on failure.
    setProfile((cur) => cur && { ...cur, [field]: next });
    try {
      const updated = await save({ [field]: next });
      // This field only: the answer may predate the other section's save, or
      // omit a switch (deploy skew, todo 651).
      setProfile((cur) => cur && { ...cur, [field]: switchValue(updated, field) ?? next });
      setNotice({ text: 'Saved', tone: 'saved' });
    } catch (err) {
      logger.error('Error updating account notification switch', {
        component: 'SettingsPage',
        error: err,
        context: { field, value: next },
      });
      setProfile((cur) => cur && { ...cur, [field]: previous });
      setNotice({
        text:
          httpStatusOf(err) === 429
            ? ACCOUNT_SWITCH_THROTTLED
            : err instanceof Error
              ? err.message
              : 'Failed to save your account switches',
        tone: 'error',
      });
    } finally {
      setSaving(false);
      setRefocusRequest((n) => n + 1);
    }
  };

  return { sectionRef, saving, notice, toggle };
}
