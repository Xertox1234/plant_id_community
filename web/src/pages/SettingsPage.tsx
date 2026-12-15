/**
 * SettingsPage Component
 *
 * Application settings page — theme controls (density, dark mode).
 * Allows users to configure app preferences and notifications.
 *
 * Features (planned):
 * - Email digest opt-in ← LIVE (todo 340)
 * - Notification preferences (push / email per event) ← LIVE (todo 343)
 * - Account-wide email / forum master switches, shared with mobile ← LIVE (todo 620)
 * - Privacy settings — blocked users ← LIVE (todo 284/M9); muted users ← LIVE (todo 347)
 * - Theme preferences (density / dark mode) ← LIVE in Phase A
 * - Language selection
 * - Account deletion ← LIVE (emails a confirmation link)
 */
import { useEffect, useRef, useState, type ChangeEvent } from 'react';
import { useTheme, type Density } from '../contexts/ThemeContext';
import {
  fetchBlockedUsers,
  unblockUser,
  fetchMutedUsers,
  unmuteUser,
  fetchMyForumProfile,
  updateMyForumProfile,
  listMyForumImages,
  deleteForumImage,
  ForumApiError,
  type UploadedImage,
} from '../services/forumService';
import { fetchProfile, updateProfile } from '../services/profileService';
import type { MasterNotificationSwitch, UserProfile } from '../types/auth';
import { specimenAvatar } from '../utils/forumAvatars';
import { httpStatusOf } from '../utils/httpError';
import { logger } from '../utils/logger';
import Eyebrow from '../components/ui/Eyebrow';
import Avatar from '../components/ui/Avatar';
import ConfirmDialog from '../components/ui/ConfirmDialog';
import BrowserNotificationsSection from '../components/settings/BrowserNotificationsSection';
import DeleteAccountSection from '../components/settings/DeleteAccountSection';
import LiveUpdatesSection from '../components/settings/LiveUpdatesSection';
import type {
  BlockedUser,
  MutedUser,
  DigestFrequency,
  ForumMyProfile,
  ForumMyProfilePatch,
  NotificationChannel,
  NotificationPreferences,
  NotificationVerb,
} from '../types/forum';

const DENSITIES: Density[] = ['comfortable', 'cozy', 'compact'];

function ThemeControls() {
  const { density, mode, setDensity, toggleMode } = useTheme();
  return (
    <div className="space-y-8 p-gutter">
      <section aria-labelledby="settings-appearance-heading">
        <Eyebrow as="h2" id="settings-appearance-heading">
          Appearance
        </Eyebrow>
        <button
          onClick={toggleMode}
          className="mt-2 rounded-pill border border-line px-4 py-2 text-ink"
        >
          {mode === 'dark' ? 'Switch to Light' : 'Switch to Dark'}
        </button>
      </section>

      <section aria-labelledby="settings-density-heading">
        <Eyebrow as="h2" id="settings-density-heading">
          Density
        </Eyebrow>
        <div className="mt-2 inline-flex rounded-pill border border-line p-1">
          {DENSITIES.map((d) => (
            <button
              key={d}
              onClick={() => setDensity(d)}
              aria-pressed={density === d}
              className={`rounded-pill px-4 py-1 capitalize ${
                density === d ? 'bg-primary text-on-primary' : 'text-ink-3'
              }`}
            >
              {d}
            </button>
          ))}
        </div>
      </section>
    </div>
  );
}

/** A master-switch save refused by the shared 30/h `profile_updates`
 * throttle (owner decision 2026-10-12, todo 651); the mobile app shows the
 * same words. */
const ACCOUNT_SWITCH_THROTTLED = 'Too many changes. Try again in a few minutes.';

const MASTER_SWITCHES: { field: MasterNotificationSwitch; label: string; detail: string }[] = [
  {
    field: 'email_notifications',
    label: 'Email notifications',
    detail:
      'Off stops every optional email, the weekly digest included. Security email (sign-in, password) always sends. The blog newsletter has its own unsubscribe link.',
  },
  {
    field: 'forum_notifications',
    label: 'Forum notifications',
    detail:
      'Off stops all forum push and forum email, the digest included. Your inbox on the site still shows everything.',
  },
  {
    field: 'usage_records',
    label: 'Usage records',
    detail:
      'On, we record which links in our emails you open and which blog posts you read while signed in. Off stops both. Records already made are deleted after 90 days.',
  },
];

/** The switches whose "off" holds back notification choices further down. */
const NOTIFICATION_SWITCHES: MasterNotificationSwitch[] = [
  'email_notifications',
  'forum_notifications',
];

/** The switch's stored value, or `undefined` when the backend did not send
 * it (deploy skew): such a switch is not rendered, never guessed. */
function masterValue(profile: UserProfile, field: MasterNotificationSwitch): boolean | undefined {
  const value: unknown = profile[field];
  return typeof value === 'boolean' ? value : undefined;
}

/**
 * The account-wide master switches (todo 620; docs/notifications-policy.md).
 * They sit above the digest and the per-event grid below and never rewrite
 * them: off holds those choices back, on restores them as stored. The mobile
 * profile edits the same two fields through the same endpoint.
 */
export function AccountNotificationSwitchesSection() {
  const [profile, setProfile] = useState<UserProfile | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loadAttempt, setLoadAttempt] = useState(0);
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

  useEffect(() => {
    let ignore = false;
    fetchProfile()
      .then((data) => {
        if (!ignore) setProfile(data);
      })
      .catch((err) => {
        if (!ignore) {
          setLoadError(err instanceof Error ? err.message : 'Failed to load your account switches');
        }
      });
    return () => {
      ignore = true;
    };
  }, [loadAttempt]);

  const retry = () => {
    setLoadError(null);
    setProfile(null);
    setLoadAttempt((n) => n + 1);
  };

  const handleToggle = async (
    event: ChangeEvent<HTMLInputElement>,
    field: MasterNotificationSwitch
  ) => {
    if (saving || !profile) return;
    const previous = masterValue(profile, field);
    if (previous === undefined) return;
    lastToggledRef.current = event.currentTarget;
    const next = !previous;
    setNotice(null);
    setSaving(true);
    // Optimistic, then the server's answer; the last SAVED value on failure.
    setProfile((cur) => cur && { ...cur, [field]: next });
    try {
      const updated = await updateProfile({ [field]: next });
      // Merged, not replaced: a response that omits a switch (deploy skew)
      // must not make it vanish after a successful save (todo 651).
      setProfile((cur) => (cur ? { ...cur, ...updated } : updated));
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

  const switches =
    profile === null
      ? []
      : MASTER_SWITCHES.flatMap((s) => {
          const value = masterValue(profile, s.field);
          return value === undefined ? [] : [{ ...s, value }];
        });
  const problem =
    loadError ??
    (profile !== null && switches.length === 0 ? 'Account switches are not available yet.' : null);
  const anyOff = switches.some((s) => !s.value && NOTIFICATION_SWITCHES.includes(s.field));

  return (
    <section
      ref={sectionRef}
      className="p-gutter"
      aria-labelledby="settings-account-switches-heading"
    >
      <Eyebrow as="h2" id="settings-account-switches-heading">
        Account-wide switches
      </Eyebrow>
      <p className="mt-1 text-sm text-ink-3">
        These apply on the web and in the app, above the digest and per-event choices below.
      </p>
      {switches.length === 0 ? (
        problem ? (
          <div className="mt-2">
            <p className="text-sm text-error">{problem}</p>
            <button
              type="button"
              onClick={retry}
              className="mt-1 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill"
            >
              Retry
            </button>
          </div>
        ) : (
          <p className="mt-2 text-sm text-ink-3">Loading…</p>
        )
      ) : (
        <ul className="mt-3 space-y-3">
          {switches.map((s) => (
            <li key={s.field}>
              <label className="flex min-h-11 items-start gap-3">
                <input
                  type="checkbox"
                  role="switch"
                  checked={s.value}
                  onChange={(event) => handleToggle(event, s.field)}
                  disabled={saving}
                  aria-busy={saving || undefined}
                  aria-describedby={`${s.field}-detail account-switches-status`}
                  className="mt-1 h-5 w-5 accent-primary focus:ring-2 focus:ring-secondary focus:outline-none disabled:opacity-50"
                />
                <span>
                  <span className="block text-sm font-medium text-ink">{s.label}</span>
                  <span id={`${s.field}-detail`} className="block text-sm text-ink-3">
                    {s.detail}
                  </span>
                </span>
              </label>
            </li>
          ))}
        </ul>
      )}
      {anyOff && (
        <p className="mt-2 text-sm text-ink-2">
          A switch is off, so some of the choices below will not be delivered until you turn it back
          on. They are kept as you set them.
        </p>
      )}
      {/* Save outcome: ALWAYS mounted, only the text swaps (docs/rules/react.md). */}
      <p
        id="account-switches-status"
        aria-live="polite"
        aria-atomic="true"
        className={
          notice
            ? `mt-2 text-sm ${notice.tone === 'error' ? 'text-error' : 'text-ink-3'}`
            : 'sr-only'
        }
      >
        {notice?.text}
      </p>
    </section>
  );
}

const DIGEST_OPTIONS: { value: DigestFrequency; label: string }[] = [
  { value: 'off', label: 'Off' },
  { value: 'weekly', label: 'Weekly' },
];

function isDigestFrequency(value: string): value is DigestFrequency {
  return DIGEST_OPTIONS.some((option) => option.value === value);
}

export function EmailDigestSection() {
  // The caller's own profile (todo 340). `digest_frequency` is the only
  // field this section edits; the rest rides along untouched.
  const [profile, setProfile] = useState<ForumMyProfile | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  // Bumped by Retry so the load effect re-runs.
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [saving, setSaving] = useState(false);
  const selectRef = useRef<HTMLSelectElement>(null);
  const [refocusRequest, setRefocusRequest] = useState(0);
  useEffect(() => {
    // Same guard as the preferences grid (todo 343 review): never yank focus
    // back from wherever the user went while the save was in flight.
    if (refocusRequest > 0 && document.activeElement === document.body) {
      selectRef.current?.focus();
    }
  }, [refocusRequest]);
  // Outcome of the last save — "Saved" or the error — rendered in ONE
  // always-mounted live region below.
  const [notice, setNotice] = useState<{ text: string; tone: 'saved' | 'error' } | null>(null);

  useEffect(() => {
    let ignore = false;
    fetchMyForumProfile()
      .then((data) => {
        if (!ignore) setProfile(data);
      })
      .catch((err) => {
        if (!ignore) {
          setLoadError(err instanceof Error ? err.message : 'Failed to load email preferences');
        }
      });
    return () => {
      ignore = true;
    };
  }, [loadAttempt]);

  const retry = () => {
    setLoadError(null);
    setLoadAttempt((n) => n + 1);
  };

  const handleChange = async (event: ChangeEvent<HTMLSelectElement>) => {
    if (saving) return; // disabled meanwhile, and a programmatic change must not race
    const next = event.target.value;
    if (!profile || !isDigestFrequency(next) || next === profile.digest_frequency) return;
    const previous = profile.digest_frequency;
    setNotice(null);
    setSaving(true);
    // Optimistic: the control shows the new choice while the save is in
    // flight (it is disabled meanwhile, so no second change can race it)…
    setProfile({ ...profile, digest_frequency: next });
    try {
      const updated = await updateMyForumProfile({ digest_frequency: next });
      setProfile(updated);
      setNotice({ text: 'Saved', tone: 'saved' });
    } catch (err) {
      logger.error('Error updating digest frequency', {
        component: 'SettingsPage',
        error: err,
        context: { digest_frequency: next },
      });
      // …and reverts to the last SAVED value when it fails.
      setProfile((cur) => (cur ? { ...cur, digest_frequency: previous } : cur));
      setNotice({
        text: err instanceof Error ? err.message : 'Failed to save email preferences',
        tone: 'error',
      });
    } finally {
      setSaving(false);
      // Disabling the select while saving blurred a keyboard user to <body>;
      // focusing here is a no-op (still disabled this tick) — the effect
      // below refocuses once React has re-enabled it (ConversationPage's
      // pattern).
      setRefocusRequest((n) => n + 1);
    }
  };

  return (
    <section className="p-gutter" aria-labelledby="settings-email-digest-heading">
      <Eyebrow as="h2" id="settings-email-digest-heading">
        Email digest
      </Eyebrow>
      <p className="mt-1 text-sm text-ink-3">
        A weekly email with new replies on topics you follow and the most active topics you have not
        seen. Off by default.
      </p>
      {profile === null ? (
        loadError ? (
          <div className="mt-2">
            <p className="text-sm text-error">{loadError}</p>
            <button
              type="button"
              onClick={retry}
              className="mt-1 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill"
            >
              Retry
            </button>
          </div>
        ) : (
          <p className="mt-2 text-sm text-ink-3">Loading…</p>
        )
      ) : (
        <div className="mt-3 flex flex-wrap items-center gap-3">
          <label htmlFor="digest-frequency" className="text-sm font-medium text-ink-2">
            Frequency
          </label>
          <select
            id="digest-frequency"
            ref={selectRef}
            value={profile.digest_frequency}
            onChange={handleChange}
            disabled={saving}
            aria-busy={saving || undefined}
            aria-describedby="digest-frequency-status"
            className="min-h-11 rounded-sm border border-line bg-surface-2/60 px-3 py-2 text-ink focus:ring-2 focus:ring-secondary focus:outline-none disabled:opacity-50"
          >
            {DIGEST_OPTIONS.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
        </div>
      )}
      {/* Save outcome — ALWAYS mounted, only the text swaps; `sr-only` while
          empty. It sits outside the load/loaded conditional above on purpose:
          a live region under a conditionally rendered ancestor is recreated
          with its content and announces nothing (docs/rules/react.md). */}
      <p
        id="digest-frequency-status"
        aria-live="polite"
        aria-atomic="true"
        className={
          notice
            ? `mt-2 text-sm ${notice.tone === 'error' ? 'text-error' : 'text-ink-3'}`
            : 'sr-only'
        }
      >
        {notice?.text}
      </p>
    </section>
  );
}

/** `optional`: a row added after the matrix first shipped, shown only when the
 * API sends it (an older backend does not have that event yet). */
const NOTIFICATION_VERBS: { verb: NotificationVerb; label: string; optional?: boolean }[] = [
  { verb: 'reply', label: 'Replies to topics you follow' },
  { verb: 'mention', label: 'Mentions' },
  { verb: 'quote', label: 'Quotes of your posts' },
  { verb: 'solution', label: 'Answer accepted' },
  // Todo 672: a new topic in a forum you watch (push only, no email).
  { verb: 'new_topic', label: 'New topics in forums you watch', optional: true },
  // A moderator's decision on your held post (2026-12-15): push only.
  { verb: 'post_approved', label: 'Your post was approved', optional: true },
  { verb: 'post_rejected', label: 'Your post was not approved', optional: true },
];

const NOTIFICATION_CHANNELS: { channel: NotificationChannel; label: string }[] = [
  { channel: 'push', label: 'Push' },
  { channel: 'email', label: 'Email' },
];

/** The profile's notification matrix, or null when there is nothing to
 * render. Web and backend deploy on separate pipelines, so a web build can
 * meet a backend that does not send `notification_preferences` yet (or sends
 * something that is not an object); indexing into it would crash the whole
 * page, so the section treats that as a load failure instead. */
function notificationMatrix(profile: ForumMyProfile | null): NotificationPreferences | null {
  // Typed optional, but a skewed backend could also send null — check at runtime.
  const matrix: unknown = profile?.notification_preferences;
  return matrix !== null && typeof matrix === 'object' ? (matrix as NotificationPreferences) : null;
}

/** One cell of the matrix — `undefined` when the backend sent no such cell,
 * i.e. the channel has no delivery path for that event (every event has
 * both since todo 624; a PATCH for a missing cell is a 400). The KEYS of the
 * object, not `NOTIFICATION_VERBS`, decide what exists, so a missing row or a
 * non-boolean value reads as "not available" too rather than throwing. */
function notificationCell(
  matrix: NotificationPreferences,
  verb: NotificationVerb,
  channel: NotificationChannel
): boolean | undefined {
  const row: Partial<Record<NotificationChannel, boolean>> | undefined = matrix[verb];
  const value = row?.[channel];
  return typeof value === 'boolean' ? value : undefined;
}

/** A copy of `profile` with ONE notification cell set. The matrix is
 * replaced, never mutated, so the optimistic flip and the revert on failure
 * each hand React a fresh reference. A profile without a matrix has no cell
 * to flip and comes back unchanged. */
function withNotificationPreference(
  profile: ForumMyProfile,
  verb: NotificationVerb,
  channel: NotificationChannel,
  value: boolean
): ForumMyProfile {
  const matrix = profile.notification_preferences;
  if (!matrix) return profile;
  return {
    ...profile,
    notification_preferences: {
      ...matrix,
      [verb]: { ...matrix[verb], [channel]: value },
    },
  };
}

type QuietHoursPatch = Pick<
  ForumMyProfilePatch,
  'quiet_hours_enabled' | 'quiet_hours_start' | 'quiet_hours_end' | 'time_zone'
>;

/** This device's IANA time zone, or "" when the browser cannot say. Quiet
 * hours are wall-clock times in the zone the client reports (owner decision
 * 2026-10-12, todo 624); the server falls back to UTC for "". */
function deviceTimeZone(): string {
  try {
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
    return typeof zone === 'string' ? zone : '';
  } catch {
    return '';
  }
}

const QUIET_TIME = /^([01]\d|2[0-3]):[0-5]\d$/;

/** One quiet-hours time. A native time input changes once per segment
 * (hours, then minutes), so the edit is a local draft and saves on blur:
 * saving on every change sent a PATCH per segment, and disabling the input
 * during that save dropped focus mid-edit (review round 1, PR #1132). The
 * field stays enabled while a save is in flight; only quiet hours being off
 * disables it. */
function QuietHoursTime({
  id,
  saved,
  enabled,
  saving,
  onCommit,
}: {
  id: string;
  saved: string;
  enabled: boolean;
  saving: boolean;
  onCommit: (value: string) => void;
}) {
  const [draft, setDraft] = useState(saved);
  // Left (blur or Enter) while another save was in flight: sent once that
  // save lands, rather than dropped (review round 2, PR #1132).
  const pending = useRef(false);
  // The saved value moved (a save landed, or was reverted): show it.
  useEffect(() => setDraft(saved), [saved]);
  const sendable = QUIET_TIME.test(draft) && draft !== saved;
  useEffect(() => {
    if (saving || !pending.current) return;
    pending.current = false;
    if (sendable) onCommit(draft);
  }, [saving, sendable, draft, onCommit]);
  const commit = () => {
    if (!sendable) {
      pending.current = false;
      setDraft(saved);
    } else if (saving) {
      pending.current = true;
    } else {
      onCommit(draft);
    }
  };
  return (
    <input
      id={id}
      type="time"
      value={draft}
      onChange={(event: ChangeEvent<HTMLInputElement>) => setDraft(event.target.value)}
      onBlur={commit}
      onKeyDown={(event) => {
        if (event.key === 'Enter') commit();
      }}
      disabled={!enabled}
      className="min-h-11 rounded-sm border border-line bg-surface-2/60 px-3 py-2 text-ink focus:ring-2 focus:ring-secondary focus:outline-none disabled:opacity-50"
    />
  );
}

/** Quiet hours (todo 624): an opt-in window during which pushes and emails
 * wait until it ends. Rendered inside the notification section, which owns
 * the profile and the one in-flight save. */
function QuietHoursControls({
  profile,
  saving,
  onSave,
}: {
  profile: ForumMyProfile;
  saving: boolean;
  onSave: (patch: QuietHoursPatch) => void;
}) {
  // A backend from before todo 624 sends none of these: offer nothing.
  if (typeof profile.quiet_hours_enabled !== 'boolean') return null;
  const enabled = profile.quiet_hours_enabled;
  const start = profile.quiet_hours_start ?? '22:00';
  const end = profile.quiet_hours_end ?? '07:00';
  const zone = deviceTimeZone();
  const shownZone = profile.time_zone || 'UTC';
  // Every save reports this device's zone, so the window follows the member.
  const withZone = (patch: QuietHoursPatch): QuietHoursPatch =>
    zone ? { ...patch, time_zone: zone } : patch;
  const onTime = (field: 'quiet_hours_start' | 'quiet_hours_end') => (value: string) =>
    onSave(withZone({ [field]: value }));

  return (
    <div className="mt-4 border-t border-line pt-3">
      <label className="flex min-h-11 items-center gap-3 text-sm font-medium text-ink-2">
        <input
          type="checkbox"
          role="switch"
          checked={enabled}
          // aria-disabled, not disabled, while a save is in flight: a disabled
          // control drops keyboard focus and leaves the tab order (review
          // round 2, PR #1132).
          onChange={() => {
            if (!saving) onSave(withZone({ quiet_hours_enabled: !enabled }));
          }}
          aria-disabled={saving}
          aria-describedby="quiet-hours-detail notification-preferences-status"
          className="h-5 w-5 accent-primary focus:ring-2 focus:ring-secondary focus:outline-none aria-disabled:opacity-50"
        />
        Quiet hours
      </label>
      <p id="quiet-hours-detail" className="mt-1 text-sm text-ink-3">
        Pushes and emails that arrive in this window wait until it ends. Your inbox on the site
        still shows everything, and security email always sends. Times are in {shownZone}.
      </p>
      <div className="mt-2 flex flex-wrap items-center gap-3">
        <label htmlFor="quiet-hours-start" className="text-sm text-ink-2">
          From
        </label>
        <QuietHoursTime
          id="quiet-hours-start"
          saved={start}
          enabled={enabled}
          saving={saving}
          onCommit={onTime('quiet_hours_start')}
        />
        <label htmlFor="quiet-hours-end" className="text-sm text-ink-2">
          Until
        </label>
        <QuietHoursTime
          id="quiet-hours-end"
          saved={end}
          enabled={enabled}
          saving={saving}
          onCommit={onTime('quiet_hours_end')}
        />
      </div>
    </div>
  );
}

export function NotificationPreferencesSection() {
  // The caller's own profile again (todo 343), fetched separately from
  // EmailDigestSection on purpose: each section owns its load/retry/save
  // state exactly as the digest section does, the PATCH is partial (only the
  // toggled cell), and every response carries the full profile, so the two
  // copies cannot disagree on anything either one renders. Every cell is
  // disabled while one save is in flight (`disabled={saving}`, the documented
  // pattern) — at 4 × 2 a per-cell pending map (BlockedUsersSection's shape)
  // would buy nothing, but it is the upgrade path for a larger grid.
  const [profile, setProfile] = useState<ForumMyProfile | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  // Bumped by Retry so the load effect re-runs.
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [saving, setSaving] = useState(false);
  // The cell toggled last. Disabling every cell while a save is in flight
  // blurs a keyboard user to <body>; the effect refocuses that cell once
  // React has re-enabled it (the digest section's pattern) — but only when
  // focus is still on <body> or somewhere in this section. A user who moved
  // on while the save was in flight keeps their place.
  const sectionRef = useRef<HTMLElement>(null);
  const lastToggledRef = useRef<HTMLInputElement | null>(null);
  const [refocusRequest, setRefocusRequest] = useState(0);
  useEffect(() => {
    if (refocusRequest === 0) return;
    const active = document.activeElement;
    const strayed =
      active !== null && active !== document.body && !sectionRef.current?.contains(active);
    if (!strayed) lastToggledRef.current?.focus();
  }, [refocusRequest]);
  // Outcome of the last save — "Saved" or the error — rendered in ONE
  // always-mounted live region below.
  const [notice, setNotice] = useState<{ text: string; tone: 'saved' | 'error' } | null>(null);

  useEffect(() => {
    let ignore = false;
    fetchMyForumProfile()
      .then((data) => {
        if (!ignore) setProfile(data);
      })
      .catch((err) => {
        if (!ignore) {
          setLoadError(
            err instanceof Error ? err.message : 'Failed to load notification preferences'
          );
        }
      });
    return () => {
      ignore = true;
    };
  }, [loadAttempt]);

  const retry = () => {
    setLoadError(null);
    setProfile(null); // back to "Loading…" — also drops a matrix-less profile
    setLoadAttempt((n) => n + 1);
  };

  const handleToggle = async (
    event: ChangeEvent<HTMLInputElement>,
    verb: NotificationVerb,
    channel: NotificationChannel
  ) => {
    if (saving) return; // every cell is disabled meanwhile; the handler guards too
    const matrix = notificationMatrix(profile);
    if (!matrix) return;
    const previous = notificationCell(matrix, verb, channel);
    if (previous === undefined) return; // no such cell is ever rendered, so nothing to save
    lastToggledRef.current = event.currentTarget;
    const next = !previous;
    setNotice(null);
    setSaving(true);
    // Optimistic: the cell shows its new state while the save is in flight.
    // Functional form, like the revert below, so the flip applies to whatever
    // profile is current rather than the render this handler closed over…
    setProfile((cur) => cur && withNotificationPreference(cur, verb, channel, next));
    try {
      // Only the toggled cell goes over the wire — the server merges it into
      // the stored overrides and answers with the full resolved matrix.
      const updated = await updateMyForumProfile({
        notification_preferences: { [verb]: { [channel]: next } },
      });
      setProfile(updated);
      setNotice({ text: 'Saved', tone: 'saved' });
    } catch (err) {
      logger.error('Error updating notification preference', {
        component: 'SettingsPage',
        error: err,
        context: { verb, channel, value: next },
      });
      // …and reverts to the last SAVED value when it fails.
      setProfile((cur) => cur && withNotificationPreference(cur, verb, channel, previous));
      setNotice({
        text: err instanceof Error ? err.message : 'Failed to save notification preferences',
        tone: 'error',
      });
    } finally {
      setSaving(false);
      setRefocusRequest((n) => n + 1);
    }
  };

  // Quiet hours (todo 624): same optimistic save-and-revert shape as a cell.
  const handleQuietHours = async (patch: QuietHoursPatch) => {
    if (saving || !profile) return;
    const previous = profile;
    setNotice(null);
    setSaving(true);
    setProfile((cur) => cur && { ...cur, ...patch });
    try {
      setProfile(await updateMyForumProfile(patch));
      setNotice({ text: 'Saved', tone: 'saved' });
    } catch (err) {
      logger.error('Error updating quiet hours', {
        component: 'SettingsPage',
        error: err,
        context: { fields: Object.keys(patch) },
      });
      setProfile(previous);
      setNotice({
        text: err instanceof Error ? err.message : 'Failed to save quiet hours',
        tone: 'error',
      });
    } finally {
      setSaving(false);
    }
  };

  const matrix = notificationMatrix(profile);
  // A loaded profile with no renderable matrix is a load failure from this
  // section's point of view (deploy skew — see notificationMatrix): the same
  // message-plus-Retry branch as a failed request, never an empty grid.
  const problem =
    loadError ??
    (profile !== null && matrix === null
      ? 'Notification preferences are not available yet.'
      : null);

  return (
    <section ref={sectionRef} className="p-gutter" aria-labelledby="settings-notifications-heading">
      <Eyebrow as="h2" id="settings-notifications-heading">
        Notifications
      </Eyebrow>
      <p className="mt-1 text-sm text-ink-3">
        In-app notifications are always on. Choose which events also reach you by push or email.
      </p>
      {matrix === null ? (
        problem ? (
          <div className="mt-2">
            <p className="text-sm text-error">{problem}</p>
            <button
              type="button"
              onClick={retry}
              className="mt-1 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill"
            >
              Retry
            </button>
          </div>
        ) : (
          <p className="mt-2 text-sm text-ink-3">Loading…</p>
        )
      ) : (
        <div className="mt-3 overflow-x-auto">
          <table className="w-full text-sm">
            <caption className="sr-only">Notification channels by event</caption>
            <thead>
              <tr className="border-b border-line">
                <th scope="col" className="py-2 pr-4 text-left font-medium text-ink-2">
                  Event
                </th>
                {NOTIFICATION_CHANNELS.map((c) => (
                  <th
                    key={c.channel}
                    scope="col"
                    className="w-20 py-2 text-center font-medium text-ink-2"
                  >
                    {c.label}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody className="divide-y divide-line">
              {/* A row the API did not send is an event this backend does not
                  have yet (new_topic, todo 672, or the moderation decisions,
                  on an older one): not shown. */}
              {NOTIFICATION_VERBS.filter((v) => !v.optional || v.verb in matrix).map((v) => (
                <tr key={v.verb}>
                  <th scope="row" className="py-2 pr-4 text-left font-normal text-ink">
                    {v.label}
                  </th>
                  {NOTIFICATION_CHANNELS.map((c) => {
                    const value = notificationCell(matrix, v.verb, c.channel);
                    return (
                      <td key={c.channel} className="py-1 text-center">
                        {value === undefined ? (
                          // The API sent no such cell: this channel has no
                          // delivery path for the event, so there is nothing
                          // to switch (and a PATCH for it would be a 400).
                          <>
                            <span aria-hidden="true" className="text-ink-3">
                              —
                            </span>
                            <span className="sr-only">Not available</span>
                          </>
                        ) : (
                          /* The label only enlarges the hit target to 44px;
                             the input's own aria-label is its accessible name. */
                          <label className="inline-flex min-h-11 min-w-11 items-center justify-center">
                            <input
                              type="checkbox"
                              checked={value}
                              onChange={(event) => handleToggle(event, v.verb, c.channel)}
                              disabled={saving}
                              aria-busy={saving || undefined}
                              aria-label={`${c.label} for ${v.label}`}
                              aria-describedby="notification-preferences-status"
                              className="h-5 w-5 accent-primary focus:ring-2 focus:ring-secondary focus:outline-none disabled:opacity-50"
                            />
                          </label>
                        )}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
          <p className="mt-2 text-sm text-ink-3">
            Email for mentions, quotes and accepted answers is off until you turn it on. A mention
            in a topic you follow sends one email: the mention email if it is on, otherwise the
            reply email.
          </p>
          {profile && (
            <QuietHoursControls profile={profile} saving={saving} onSave={handleQuietHours} />
          )}
        </div>
      )}
      {/* Save outcome — ALWAYS mounted, only the text swaps; `sr-only` while
          empty. Outside the load/loaded conditional above on purpose: a live
          region under a conditionally rendered ancestor is recreated with its
          content and announces nothing (docs/rules/react.md). */}
      <p
        id="notification-preferences-status"
        aria-live="polite"
        aria-atomic="true"
        className={
          notice
            ? `mt-2 text-sm ${notice.tone === 'error' ? 'text-error' : 'text-ink-3'}`
            : 'sr-only'
        }
      >
        {notice?.text}
      </p>
    </section>
  );
}

function BlockedUsersSection() {
  const [blocked, setBlocked] = useState<BlockedUser[] | null>(null);
  // A failed LOAD (shown with Retry in place of the list) is kept apart from a
  // failed Unblock (shown above the list, cleared by the next attempt): F133.
  const [loadError, setLoadError] = useState<string | null>(null);
  // Bumped by Retry so the load effect re-runs.
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [error, setError] = useState<string | null>(null);
  // Per-row pending state (username -> in flight) so unblocking one row
  // doesn't disable every other row's button.
  const [pending, setPending] = useState<Record<string, boolean>>({});

  useEffect(() => {
    let active = true;
    fetchBlockedUsers()
      .then((data) => {
        if (active) setBlocked(data);
      })
      .catch((err) => {
        if (active)
          setLoadError(err instanceof Error ? err.message : 'Failed to load blocked users');
      });
    return () => {
      active = false;
    };
  }, [loadAttempt]);

  const retry = () => {
    setLoadError(null);
    setLoadAttempt((n) => n + 1);
  };

  const handleUnblock = async (username: string) => {
    setError(null);
    setPending((prev) => ({ ...prev, [username]: true }));
    try {
      await unblockUser(username);
      // Removed from the list on success — no refetch needed, matches the
      // low-cardinality, unpaginated shape of GET /me/blocks/.
      setBlocked((prev) => (prev ? prev.filter((u) => u.username !== username) : prev));
    } catch (err) {
      logger.error('Error unblocking user', {
        component: 'SettingsPage',
        error: err,
        context: { username },
      });
      setError(err instanceof Error ? err.message : 'Failed to unblock user');
    } finally {
      setPending((prev) => {
        const next = { ...prev };
        delete next[username];
        return next;
      });
    }
  };

  return (
    <section className="p-gutter" aria-labelledby="settings-blocked-heading">
      <Eyebrow as="h2" id="settings-blocked-heading">
        Blocked users
      </Eyebrow>
      {error && (
        <p role="alert" className="mt-2 text-sm text-error">
          {error}
        </p>
      )}
      {blocked === null ? (
        loadError ? (
          <div className="mt-2">
            <p role="alert" className="text-sm text-error">
              {loadError}
            </p>
            <button
              type="button"
              onClick={retry}
              className="mt-1 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill"
            >
              Retry
            </button>
          </div>
        ) : (
          <p className="mt-2 text-sm text-ink-3">Loading…</p>
        )
      ) : blocked.length === 0 ? (
        <p className="mt-2 text-sm text-ink-3">You haven't blocked anyone.</p>
      ) : (
        <ul className="mt-2 divide-y divide-line">
          {blocked.map((u) => (
            <li key={u.username} className="flex items-center justify-between gap-3 py-3">
              <div className="flex items-center gap-3 min-w-0">
                <Avatar src={u.avatar || specimenAvatar(u.username)} alt="" size="md" />
                <span className="truncate text-ink">{u.display_name || u.username}</span>
              </div>
              <button
                type="button"
                onClick={() => handleUnblock(u.username)}
                disabled={!!pending[u.username]}
                className="min-h-11 shrink-0 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill disabled:opacity-50"
              >
                Unblock
              </button>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function MutedUsersSection() {
  // Mirror of BlockedUsersSection (todo 347): same per-row pending state,
  // same local removal without a refetch.
  const [muted, setMuted] = useState<MutedUser[] | null>(null);
  // A failed LOAD (shown with Retry in place of the list) is kept apart from a
  // failed Unmute (shown above the list, cleared by the next attempt): F133.
  const [loadError, setLoadError] = useState<string | null>(null);
  // Bumped by Retry so the load effect re-runs.
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState<Record<string, boolean>>({});

  useEffect(() => {
    let active = true;
    fetchMutedUsers()
      .then((data) => {
        if (active) setMuted(data);
      })
      .catch((err) => {
        if (active) setLoadError(err instanceof Error ? err.message : 'Failed to load muted users');
      });
    return () => {
      active = false;
    };
  }, [loadAttempt]);

  const retry = () => {
    setLoadError(null);
    setLoadAttempt((n) => n + 1);
  };

  const handleUnmute = async (username: string) => {
    setError(null);
    setPending((prev) => ({ ...prev, [username]: true }));
    try {
      await unmuteUser(username);
      setMuted((prev) => (prev ? prev.filter((u) => u.username !== username) : prev));
    } catch (err) {
      logger.error('Error unmuting user', {
        component: 'SettingsPage',
        error: err,
        context: { username },
      });
      setError(err instanceof Error ? err.message : 'Failed to unmute user');
    } finally {
      setPending((prev) => {
        const next = { ...prev };
        delete next[username];
        return next;
      });
    }
  };

  return (
    <section className="p-gutter" aria-labelledby="settings-muted-heading">
      <Eyebrow as="h2" id="settings-muted-heading">
        Muted users
      </Eyebrow>
      <p className="mt-1 text-sm text-ink-3">
        Muting hides a member's posts and notifications from you only — they can still see and
        message you. Block for the stronger, two-way version.
      </p>
      {error && (
        <p role="alert" className="mt-2 text-sm text-error">
          {error}
        </p>
      )}
      {muted === null ? (
        loadError ? (
          <div className="mt-2">
            <p role="alert" className="text-sm text-error">
              {loadError}
            </p>
            <button
              type="button"
              onClick={retry}
              className="mt-1 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill"
            >
              Retry
            </button>
          </div>
        ) : (
          <p className="mt-2 text-sm text-ink-3">Loading…</p>
        )
      ) : muted.length === 0 ? (
        <p className="mt-2 text-sm text-ink-3">You haven't muted anyone.</p>
      ) : (
        <ul className="mt-2 divide-y divide-line">
          {muted.map((u) => (
            <li key={u.username} className="flex items-center justify-between gap-3 py-3">
              <div className="flex items-center gap-3 min-w-0">
                <Avatar src={u.avatar || specimenAvatar(u.username)} alt="" size="md" />
                <span className="truncate text-ink">{u.display_name || u.username}</span>
              </div>
              <button
                type="button"
                onClick={() => handleUnmute(u.username)}
                disabled={!!pending[u.username]}
                className="min-h-11 shrink-0 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill disabled:opacity-50"
              >
                Unmute
              </button>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

/**
 * My forum photos (todo 374).
 *
 * The self-service half of the forum image-ownership work: the backend grants
 * every member Wagtail's real `add_image` + `choose_image` on the forum
 * collection and exposes `DELETE /forum/images/<id>/`, ownership-checked
 * through `permission_policy` (so a moderator's `change_image` composes for
 * free). Until this section existed, a member could share a photo and never
 * take it back.
 *
 * Owns its own load/delete state rather than lifting it, exactly as every other
 * section in this file does — see NotificationPreferencesSection's note on why
 * that is deliberate here.
 *
 * The confirm copy names the consequence out loud. Deleting is SAFE server-side
 * (an `image` block resolves a missing id to null and the identification
 * attachment is SET_NULL, so both render a no-photo fallback rather than
 * breaking) — but "safe" is not "invisible": the photo really does disappear
 * from posts the user already published, and someone who does not expect that
 * will experience it as data loss.
 */
// How a photo is named to assistive tech and in the confirm copy. Every photo
// carries its grid position, so neither two untitled photos nor two with the
// same alt text ever share a name.
function photoName(image: UploadedImage, index: number): string {
  return image.alt ? `photo ${index + 1}: ${image.alt}` : `untitled photo ${index + 1}`;
}

export function MyForumImagesSection() {
  const [images, setImages] = useState<UploadedImage[] | null>(null);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [forbidden, setForbidden] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  // Per-row pending state, matching BlockedUsersSection: deleting one photo
  // must not disable every other row's button.
  const [pending, setPending] = useState<Record<number, boolean>>({});
  // The image awaiting confirmation; null = dialog closed.
  const [confirming, setConfirming] = useState<UploadedImage | null>(null);

  useEffect(() => {
    let active = true;
    listMyForumImages()
      .then((page) => {
        if (!active) return;
        setImages(page.items);
        setNextCursor(page.meta.next ?? null);
      })
      .catch((err: unknown) => {
        if (!active) return;
        // Branch on STATUS, not message text — DRF's PermissionDenied sentence
        // contains neither "403" nor "forbidden".
        if (err instanceof ForumApiError && err.status === 403) {
          setForbidden(true);
        } else {
          setError(err instanceof Error ? err.message : 'Failed to load your photos');
        }
        setImages([]);
      });
    return () => {
      active = false;
    };
  }, []);

  const handleLoadMore = async () => {
    if (!nextCursor || loadingMore) return;
    setLoadingMore(true);
    setError(null);
    try {
      const page = await listMyForumImages({ cursor: nextCursor });
      setImages((prev) => [...(prev ?? []), ...page.items]);
      setNextCursor(page.meta.next ?? null);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to load more photos');
    } finally {
      setLoadingMore(false);
    }
  };

  const handleDelete = async (image: UploadedImage) => {
    setConfirming(null);
    setPending((prev) => ({ ...prev, [image.id]: true }));
    setError(null);
    const dropRow = () =>
      setImages((prev) => (prev ? prev.filter((i) => i.id !== image.id) : prev));
    try {
      await deleteForumImage(image.id);
      // Dropped locally on success rather than refetching: a cursor page would
      // have to be re-walked from the start, and the row is definitively gone.
      dropRow();
    } catch (err) {
      // 404 = already gone (deleted in another tab, or by a moderator). The
      // outcome the user asked for holds, so drop the row rather than leave a
      // Delete button wired to an id that no longer exists.
      if (err instanceof ForumApiError && err.status === 404) {
        dropRow();
        return;
      }
      logger.error('Error deleting forum image', {
        component: 'SettingsPage',
        error: err,
        context: { imageId: image.id },
      });
      setError(err instanceof Error ? err.message : 'Failed to delete photo');
    } finally {
      setPending((prev) => {
        const next = { ...prev };
        delete next[image.id];
        return next;
      });
    }
  };

  return (
    <section className="p-gutter" aria-labelledby="settings-forum-photos-heading">
      <Eyebrow as="h2" id="settings-forum-photos-heading">
        Your forum photos
      </Eyebrow>
      {error && <p className="mt-2 text-sm text-error">{error}</p>}
      {images === null ? (
        <p className="mt-2 text-sm text-ink-3">Loading…</p>
      ) : forbidden ? (
        <p className="mt-2 text-sm text-ink-3" data-testid="forum-images-forbidden">
          Your account isn&apos;t a forum member yet, so it has no photo library.
        </p>
      ) : images.length === 0 && !error ? (
        <p className="mt-2 text-sm text-ink-3" data-testid="forum-images-empty">
          You haven&apos;t shared any photos to the forum yet.
        </p>
      ) : (
        <>
          <ul className="mt-2 grid grid-cols-2 gap-3 sm:grid-cols-3">
            {images.map((image, index) => (
              <li key={image.id} className="flex flex-col gap-2">
                <img
                  src={image.url}
                  alt={image.alt || ''}
                  loading="lazy"
                  className="aspect-square w-full rounded-md border border-line object-cover"
                />
                <button
                  type="button"
                  onClick={() => setConfirming(image)}
                  disabled={!!pending[image.id]}
                  // The <img> is a sibling, not part of the button's name, so a
                  // bare "Delete" would announce identically on every row.
                  aria-label={`${pending[image.id] ? 'Deleting' : 'Delete'} ${photoName(image, index)}`}
                  className="min-h-11 px-3 py-1 text-sm text-error hover:bg-error/10 rounded-pill disabled:opacity-50"
                >
                  {pending[image.id] ? 'Deleting…' : 'Delete'}
                </button>
              </li>
            ))}
          </ul>
          {nextCursor && (
            <button
              type="button"
              onClick={handleLoadMore}
              disabled={loadingMore}
              className="mt-4 min-h-11 px-3 py-1 text-sm text-primary hover:bg-primary/10 rounded-pill disabled:opacity-50"
            >
              {loadingMore ? 'Loading…' : 'Load more'}
            </button>
          )}
        </>
      )}
      <ConfirmDialog
        open={confirming !== null}
        title="Delete this photo?"
        message={`This removes ${confirming ? photoName(confirming, images?.indexOf(confirming) ?? 0) : 'the photo'} from your library AND from any post you've already shared it in — those posts will show no photo. This can't be undone.`}
        confirmLabel="Delete"
        onConfirm={() => confirming && void handleDelete(confirming)}
        onCancel={() => setConfirming(null)}
      />
    </section>
  );
}

export default function SettingsPage() {
  return (
    <div className="max-w-4xl mx-auto px-4 py-12">
      {/* Page Header */}
      <div className="mb-8">
        <h1 className="text-3xl font-bold text-ink">Settings</h1>
        <p className="mt-2 text-ink-3">Manage your application preferences and account settings</p>
      </div>

      {/* Theme Controls */}
      <ThemeControls />

      {/* Account-wide master switches, shared with mobile (todo 620) */}
      <AccountNotificationSwitchesSection />

      {/* Email digest (todo 340) */}
      <EmailDigestSection />

      {/* Notification preferences (todo 343) */}
      <NotificationPreferencesSection />

      {/* Browser (Web Push) notifications for this device (todo 413) */}
      <BrowserNotificationsSection />

      {/* Live forum updates for this browser (forum live replies, slice 3) */}
      <LiveUpdatesSection />

      {/* Blocked users (todo 284/M9) */}
      <BlockedUsersSection />

      {/* Muted users (todo 347) */}
      <MutedUsersSection />

      {/* Forum photo library — reuse + self-service delete (todo 374) */}
      <MyForumImagesSection />

      {/* Account deletion — emails a confirmation link */}
      <DeleteAccountSection />
    </div>
  );
}
