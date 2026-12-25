import { afterEach, describe, expect, it, vi } from 'vitest';
import { coverProblem, coverUploads } from './eventCover';
import { EventGone, EventRequestError, eventsService } from '../services/eventsService';
import type { EventDetail } from '../types/events';

vi.mock('../services/eventsService', async (orig) => ({
  ...(await orig<typeof import('../services/eventsService')>()),
  eventsService: { setCover: vi.fn(), removeCover: vi.fn() },
}));
const setCover = vi.mocked(eventsService.setCover);
const removeCover = vi.mocked(eventsService.removeCover);
const saved = { slug: 'a', cover_url: 'https://media.example.com/a.jpg' } as EventDetail;

const file = (name: string, type: string, size = 10) => {
  const made = new File(['x'], name, { type });
  Object.defineProperty(made, 'size', { value: size });
  return made;
};
const photo = file('market.jpg', 'image/jpeg');
const offline = new EventRequestError('offline', 'Check your connection and try again.');
const leaving = () => {
  const event = new Event('beforeunload', { cancelable: true });
  window.dispatchEvent(event);
  return event.defaultPrevented;
};

describe('coverProblem', () => {
  it('takes what the server takes', () => {
    for (const [name, type] of [
      ['a.jpg', 'image/jpeg'],
      ['a.JPEG', 'image/jpeg'],
      ['a.png', 'image/png'],
      ['a.gif', 'image/gif'],
      ['a.webp', 'image/webp'],
    ]) {
      expect(coverProblem(file(name, type))).toBeNull();
    }
    expect(coverProblem(file('a.jpg', 'image/jpeg', 10 * 1024 * 1024))).toBeNull();
  });

  it('refuses another kind, by its type or its name', () => {
    expect(coverProblem(file('a.heic', 'image/heic'))).toMatch(/JPEG, PNG, GIF or WebP/);
    expect(coverProblem(file('a.jpg', 'application/pdf'))).toMatch(/JPEG/);
    expect(coverProblem(file('photo', 'image/jpeg'))).toMatch(/JPEG/);
  });

  it('refuses more than 10 MB', () => {
    expect(coverProblem(file('a.jpg', 'image/jpeg', 10 * 1024 * 1024 + 1))).toMatch(/10 MB/);
  });
});

describe('coverUploads', () => {
  afterEach(() => coverUploads.drop('a'));

  it('keeps the photo until it is saved, and asks before the tab closes', async () => {
    setCover.mockRejectedValueOnce(offline).mockResolvedValueOnce(saved);
    await coverUploads.send('a', photo);
    expect(coverUploads.get('a')).toMatchObject({ change: photo, sending: false, error: offline });
    expect(leaving()).toBe(true);
    await coverUploads.send('a', photo);
    expect(setCover).toHaveBeenLastCalledWith('a', photo);
    expect(coverUploads.get('a')).toMatchObject({ saved, change: null, error: null });
    expect(leaving()).toBe(false);
  });

  it('sends one at a time', async () => {
    setCover.mockResolvedValue(saved);
    await Promise.all([coverUploads.send('a', photo), coverUploads.send('a', photo)]);
    expect(setCover).toHaveBeenCalledTimes(1);
  });

  it('forgets a photo whose event is gone', async () => {
    setCover.mockRejectedValue(new EventGone());
    await coverUploads.send('a', photo);
    expect(coverUploads.get('a')).toBeUndefined();
    expect(leaving()).toBe(false);
  });

  it('tells whoever listens', async () => {
    setCover.mockResolvedValue(saved);
    const heard = vi.fn();
    const stop = coverUploads.subscribe(heard);
    await coverUploads.send('a', photo);
    expect(heard).toHaveBeenCalledTimes(2);
    stop();
    coverUploads.drop('a');
    expect(heard).toHaveBeenCalledTimes(2);
  });

  it('forgets every photo with its account, and a late answer does not bring one back', async () => {
    let answer!: (event: EventDetail) => void;
    setCover.mockReturnValueOnce(new Promise((resolve) => (answer = resolve)));
    const sending = coverUploads.send('a', photo);
    const send = coverUploads.sender();
    coverUploads.forget();
    expect(coverUploads.get('a')).toBeUndefined();
    expect(leaving()).toBe(false);
    answer(saved);
    await sending;
    expect(coverUploads.get('a')).toBeUndefined();

    setCover.mockClear();
    await send('b', photo);
    expect(setCover).not.toHaveBeenCalled();
  });

  it('nor does a late failure', async () => {
    let fail!: (error: Error) => void;
    setCover.mockReturnValueOnce(new Promise((_, reject) => (fail = reject)));
    const sending = coverUploads.send('a', photo);
    coverUploads.forget();
    fail(offline);
    await sending;
    expect(coverUploads.get('a')).toBeUndefined();
  });

  it('takes the photo off, and keeps that to do again if it fails', async () => {
    const bare = { slug: 'a', cover_url: null } as EventDetail;
    removeCover.mockRejectedValueOnce(offline).mockResolvedValueOnce(bare);
    await coverUploads.send('a', 'remove');
    expect(coverUploads.get('a')).toMatchObject({ change: 'remove', error: offline });
    await coverUploads.send('a', 'remove');
    expect(removeCover).toHaveBeenLastCalledWith('a');
    expect(coverUploads.get('a')).toMatchObject({ saved: bare, change: null, error: null });
  });

  it('sends the latest choice after the one under way, never beside it', async () => {
    let answer!: (event: EventDetail) => void;
    setCover.mockReset().mockReturnValueOnce(new Promise((resolve) => (answer = resolve)));
    const other = file('other.png', 'image/png');
    const first = coverUploads.send('a', photo);
    void coverUploads.send('a', other);
    expect(setCover).toHaveBeenCalledTimes(1);
    setCover.mockResolvedValueOnce({ ...saved, cover_url: 'other' });
    answer(saved);
    await first;
    expect(setCover.mock.calls.map(([, sent]) => sent)).toEqual([photo, other]);
    expect(coverUploads.get('a')?.saved?.cover_url).toBe('other');
  });

  /** One photo under way and another waiting for it. */
  const two = () => {
    let answer!: (event: EventDetail) => void;
    setCover.mockReset().mockReturnValueOnce(new Promise((resolve) => (answer = resolve)));
    const other = file('other.png', 'image/png');
    const first = coverUploads.send('a', photo);
    void coverUploads.send('a', other);
    return { other, first, answer };
  };

  it('passes on what the first one saved, even if the next one fails', async () => {
    const { other, first, answer } = two();
    setCover.mockRejectedValueOnce(offline);
    answer(saved);
    await first;
    expect(coverUploads.get('a')).toMatchObject({ change: other, error: offline, saved });
    // The other photo is still to be saved.
    expect(leaving()).toBe(true);
    // Once it is on the page, a later look does not bring it back.
    coverUploads.shown('a');
    expect(coverUploads.get('a')).toMatchObject({ change: other, error: offline, saved: null });
  });

  it('sends no waiting photo once the account has left', async () => {
    const { first, answer } = two();
    coverUploads.forget();
    answer(saved);
    await first;
    expect(setCover).toHaveBeenCalledTimes(1);
    expect(coverUploads.get('a')).toBeUndefined();
  });

  it('nor once it is given up, but still says what the first one did', async () => {
    const { first, answer } = two();
    coverUploads.drop('a');
    answer(saved);
    await first;
    expect(setCover).toHaveBeenCalledTimes(1);
    expect(coverUploads.get('a')).toMatchObject({ change: null, saved });
  });
});
