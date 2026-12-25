import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { AxiosError, type InternalAxiosRequestConfig } from 'axios';
import { AccountNotificationSwitchesSection } from '../../pages/SettingsPage';
import * as profileService from '../../services/profileService';
import type { UserProfile } from '../../types/auth';

vi.mock('../../services/profileService');
vi.mock('../../services/forumService');

const legacy: UserProfile = {
  id: 1,
  username: 'tinycactus',
  email: 'tinycactus@example.test',
  first_name: '',
  last_name: '',
  display_name: 'tinycactus',
  bio: '',
  location: '',
  website: '',
  email_notifications: true,
  forum_notifications: true,
};
const profile: UserProfile = {
  ...legacy,
  event_push_notifications: true,
  event_email_notifications: true,
};

const fetchProfile = vi.mocked(profileService.fetchProfile);
const updateProfile = vi.mocked(profileService.updateProfile);

const pushSwitch = () => screen.findByRole('switch', { name: 'Event push notifications' });
const emailSwitch = () => screen.findByRole('switch', { name: 'Event email notifications' });
const accountEmail = () => screen.findByRole('switch', { name: /^Email notifications/ });
const status = () => document.getElementById('event-notifications-status');
const HELD = /event email is held back/i;

// Rendered through the account-wide section, which loads the profile both use.
const renderSection = () => render(<AccountNotificationSwitchesSection />);

beforeEach(() => {
  fetchProfile.mockResolvedValue({ ...profile });
});

describe('EventNotificationsSection', () => {
  it('shows both switches as stored, from one profile fetch', async () => {
    fetchProfile.mockResolvedValue({ ...profile, event_email_notifications: false });
    renderSection();

    expect(await pushSwitch()).toBeChecked();
    expect(await emailSwitch()).not.toBeChecked();
    expect(screen.getByRole('region', { name: "Events I'm attending" })).toBeInTheDocument();
    expect(
      screen.getByText(
        'When a date is cancelled, moved or back on. Email is for cancelled and back on only.'
      )
    ).toBeInTheDocument();
    expect(screen.queryByText(HELD)).toBeNull();
    expect(fetchProfile).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['event_push_notifications', pushSwitch, emailSwitch],
    ['event_email_notifications', emailSwitch, pushSwitch],
  ] as const)('saves only %s', async (field, toggled, other) => {
    updateProfile.mockResolvedValue({ ...profile, [field]: false });
    renderSection();
    await userEvent.click(await toggled());

    await waitFor(() => expect(status()).toHaveTextContent('Saved'));
    expect(updateProfile.mock.calls).toEqual([[{ [field]: false }]]);
    expect(await toggled()).not.toBeChecked();
    expect(await toggled()).toHaveFocus();
    expect(await other()).toBeChecked();
  });

  it('goes back to the saved value and says so when a save is refused', async () => {
    updateProfile.mockRejectedValue(new Error('Server unavailable'));
    renderSection();
    await userEvent.click(await pushSwitch());

    await waitFor(() => expect(status()).toHaveTextContent('Server unavailable'));
    expect(await pushSwitch()).toBeChecked();
    expect(await pushSwitch()).not.toHaveAttribute('aria-disabled');
    // The outcome shows in this section only.
    expect(document.getElementById('account-switches-status')).toBeEmptyDOMElement();
  });

  it('a 429 says to try again later, in the words the switches above use', async () => {
    const config = { headers: {} } as InternalAxiosRequestConfig;
    const response = { data: {}, status: 429, statusText: '', headers: {}, config };
    updateProfile.mockRejectedValue(
      new Error('Request was throttled.', {
        cause: new AxiosError('429', AxiosError.ERR_BAD_REQUEST, config, {}, response),
      })
    );
    renderSection();
    await userEvent.click(await emailSwitch());

    await waitFor(() =>
      expect(status()).toHaveTextContent('Too many changes. Try again in a few minutes.')
    );
    expect(await emailSwitch()).toBeChecked();
  });

  it('is absent when the backend does not send the fields', async () => {
    fetchProfile.mockResolvedValue({ ...legacy });
    renderSection();

    await accountEmail();
    expect(screen.queryByText("Events I'm attending")).toBeNull();
  });

  it('adds no second error or Retry when the profile fails to load', async () => {
    fetchProfile.mockRejectedValue(new Error('Offline'));
    renderSection();

    expect(await screen.findAllByText('Offline')).toHaveLength(1);
    expect(screen.getAllByRole('button', { name: 'Retry' })).toHaveLength(1);
    expect(screen.queryByText("Events I'm attending")).toBeNull();
  });

  it('says event email is held back while the account email switch is off, and stays usable', async () => {
    fetchProfile.mockResolvedValue({ ...profile, email_notifications: false });
    updateProfile.mockResolvedValue({
      ...profile,
      email_notifications: false,
      event_email_notifications: false,
    });
    renderSection();

    expect(await screen.findByText(HELD)).toBeInTheDocument();
    expect(await emailSwitch()).toBeChecked(); // its own value, not the master's
    expect(await emailSwitch()).toHaveAccessibleDescription(HELD);
    expect(await pushSwitch()).not.toHaveAccessibleDescription(HELD);

    await userEvent.click(await emailSwitch());
    await waitFor(() => expect(status()).toHaveTextContent('Saved'));
    expect(await emailSwitch()).not.toBeChecked();
  });

  it('the hint follows the account switch at once, and goes when that save fails', async () => {
    let refuse!: (reason: Error) => void;
    updateProfile.mockReturnValue(new Promise((_, reject) => (refuse = reject)));
    renderSection();
    await userEvent.click(await accountEmail());

    expect(screen.getByText(HELD)).toBeInTheDocument();
    await waitFor(() => expect(updateProfile).toHaveBeenCalled());
    refuse(new Error('Server unavailable'));
    await waitFor(() => expect(screen.queryByText(HELD)).toBeNull());
    expect(await accountEmail()).toBeChecked();
  });

  it('the forum switch does not claim to hold event notices back', async () => {
    fetchProfile.mockResolvedValue({ ...profile, forum_notifications: false });
    renderSection();

    expect(
      await screen.findByText(/some of the forum choices below will not be delivered/)
    ).toBeInTheDocument();
    expect(screen.queryByText(HELD)).toBeNull();
  });

  it('saves from both sections go out one at a time and keep each other', async () => {
    // The server rewrites the whole account row on every save, so two requests
    // in flight could store each other's old value.
    const answers: ((value: UserProfile) => void)[] = [];
    updateProfile.mockImplementation(() => new Promise((resolve) => answers.push(resolve)));
    renderSection();

    await userEvent.click(await accountEmail());
    await userEvent.click(await emailSwitch());
    expect(updateProfile.mock.calls).toEqual([[{ email_notifications: false }]]);
    expect(await emailSwitch()).not.toBeChecked();

    // Answered before the second save: event email is still on in it.
    answers[0]({ ...profile, email_notifications: false });
    await waitFor(() => expect(updateProfile).toHaveBeenCalledTimes(2));
    expect(updateProfile).toHaveBeenLastCalledWith({ event_email_notifications: false });
    expect(await emailSwitch()).not.toBeChecked();

    answers[1]({ ...profile, email_notifications: false, event_email_notifications: false });
    await waitFor(() => expect(status()).toHaveTextContent('Saved'));
    expect(await accountEmail()).not.toBeChecked();
    expect(await emailSwitch()).not.toBeChecked();
  });

  it('keeps focus on the switch in use while both sections save, and never disables one', async () => {
    const answers: ((value: UserProfile) => void)[] = [];
    updateProfile.mockImplementation(() => new Promise((resolve) => answers.push(resolve)));
    renderSection();
    const [account, event] = [await accountEmail(), await emailSwitch()];
    const expectInUse = () => {
      expect(event).toHaveFocus();
      for (const each of screen.getAllByRole('switch')) expect(each).toBeEnabled();
    };

    account.focus();
    await userEvent.keyboard(' ');
    event.focus();
    await userEvent.keyboard(' ');
    expectInUse();
    expect(account).toHaveAttribute('aria-disabled', 'true');
    expect(event).toHaveAttribute('aria-disabled', 'true');

    answers[0]({ ...profile, email_notifications: false });
    await waitFor(() => expect(account).not.toHaveAttribute('aria-disabled'));
    expectInUse();

    // Pressed again before its own save is answered: nothing changes or is sent.
    await userEvent.keyboard(' ');
    expect(event).not.toBeChecked();
    expect(account).not.toBeChecked();
    expect(updateProfile.mock.calls).toEqual([
      [{ email_notifications: false }],
      [{ event_email_notifications: false }],
    ]);

    answers[1]({ ...profile, email_notifications: false, event_email_notifications: false });
    await waitFor(() => expect(event).not.toHaveAttribute('aria-disabled'));
    expectInUse();
    expect(event).not.toBeChecked();
  });

  it('a refused save does not stop the one waiting behind it', async () => {
    updateProfile
      .mockRejectedValueOnce(new Error('Server unavailable'))
      .mockResolvedValueOnce({ ...profile, event_push_notifications: false });
    renderSection();
    const [account, push] = [await accountEmail(), await pushSwitch()];
    account.click();
    push.click();

    await waitFor(() => expect(status()).toHaveTextContent('Saved'));
    expect(await accountEmail()).toBeChecked();
    expect(await pushSwitch()).not.toBeChecked();
  });
});
