import type { Dispatch, SetStateAction } from 'react';
import { switchValue, useAccountSwitches, type SaveAccount } from '../../hooks/useAccountSwitches';
import type { EventNotificationSwitch, UserProfile } from '../../types/auth';
import Eyebrow from '../ui/Eyebrow';

const EVENT_SWITCHES: { field: EventNotificationSwitch; label: string }[] = [
  { field: 'event_push_notifications', label: 'Event push notifications' },
  { field: 'event_email_notifications', label: 'Event email notifications' },
];

/**
 * Notices about event dates the member is attending (docs/notifications-policy.md).
 * The account-wide email switch holds the email one back; the forum switch
 * holds back neither.
 */
export default function EventNotificationsSection({
  profile,
  setProfile,
  save,
}: {
  profile: UserProfile;
  setProfile: Dispatch<SetStateAction<UserProfile | null>>;
  save: SaveAccount;
}) {
  const { sectionRef, saving, notice, toggle } = useAccountSwitches(profile, setProfile, save);
  const switches = EVENT_SWITCHES.flatMap((s) => {
    const value = switchValue(profile, s.field);
    return value === undefined ? [] : [{ ...s, value }];
  });
  if (switches.length === 0) return null;
  const emailHeld =
    profile.email_notifications === false &&
    switches.some((s) => s.field === 'event_email_notifications');

  return (
    <section
      ref={sectionRef}
      className="p-gutter"
      aria-labelledby="settings-event-notifications-heading"
    >
      <Eyebrow as="h2" id="settings-event-notifications-heading">
        Events I&apos;m attending
      </Eyebrow>
      <p id="event-notifications-detail" className="mt-1 text-sm text-ink-3">
        When a date is cancelled, moved or back on. Email is for cancelled and back on only.
      </p>
      <ul className="mt-1">
        {switches.map((s) => (
          <li key={s.field}>
            <label className="flex min-h-11 items-center gap-3">
              <input
                type="checkbox"
                role="switch"
                checked={s.value}
                onChange={(event) => toggle(event, s.field)}
                disabled={saving}
                aria-busy={saving || undefined}
                aria-describedby={`event-notifications-detail${
                  emailHeld && s.field === 'event_email_notifications' ? ' event-email-held' : ''
                } event-notifications-status`}
                className="h-5 w-5 shrink-0 accent-primary focus:ring-2 focus:ring-secondary focus:outline-none disabled:opacity-50"
              />
              <span className="text-sm font-medium text-ink">{s.label}</span>
            </label>
          </li>
        ))}
      </ul>
      {emailHeld && (
        <p id="event-email-held" className="mt-1 text-sm text-ink-2">
          Your account-wide email switch is off, so event email is held back until you turn it back
          on.
        </p>
      )}
      {/* Save outcome: ALWAYS mounted, only the text swaps (docs/rules/react.md). */}
      <p
        id="event-notifications-status"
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
