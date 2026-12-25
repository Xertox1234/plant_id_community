/**
 * What the host sees at the top of their event: that it has just gone live or
 * been changed, and how its photo is doing. The photo is sent after the event
 * is, so it can fail on its own; it is then still here to send again.
 */
import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import PhotoButton from './PhotoButton';
import Button from '../ui/Button';
import { buttonClassNames } from '../ui/buttonStyles';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { EventRequestError } from '../../services/eventsService';
import { coverUploads, type CoverChange } from '../../utils/eventCover';
import { eventErrorText } from '../../utils/eventErrors';
import type { JustEdited, JustPublished } from '../../types/events';

type News = 'published' | JustEdited['edited'];
/** What the news says of the event itself; a photo on its own has no words yet. */
const NEWS: Partial<Record<News, string>> = {
  published: 'Your event is live',
  saved: 'Your changes are saved',
};
const ENDED = {
  added: 'Your photo is added.',
  removed: 'Your photo is removed.',
  skipped: 'No photo added.',
  notNew: 'The new photo wasn’t added.',
  kept: 'The photo wasn’t changed.',
};

interface EventPhotoNoticeProps {
  slug: string;
  /** The event has a photo, whatever becomes of the one being sent. */
  hasPhoto: boolean;
  /** With the address of the photo the event has now, if any. */
  onSaved: (coverUrl: string | null) => void;
}

export default function EventPhotoNotice({ slug, hasPhoto, onSaved }: EventPhotoNoticeProps) {
  const announce = useAnnounce();
  const navigate = useNavigate();
  const { pathname, search, state } = useLocation();
  const upload = useSyncExternalStore(coverUploads.subscribe, () => coverUploads.get(slug));
  // `thread` came with `published` and is `EventBody`'s to show. It is taken out
  // here: two of these navigations at once would each put back what the other took.
  const { published, edited, thread, ...rest } = (state ?? {}) as Partial<
    JustPublished & JustEdited
  >;
  const isNews = !!(published || edited || thread);
  const [news] = useState<News | undefined>(published ? 'published' : edited);
  const [ended, setEnded] = useState<keyof typeof ENDED | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [retrying, setRetrying] = useState(false);

  // It is news once: not after a reload, nor on the way back here. What else the
  // state holds stays, such as the list the event was opened from.
  const restRef = useRef(rest);
  useEffect(() => {
    restRef.current = rest;
  });
  useEffect(() => {
    if (!isNews) return;
    const kept = Object.keys(restRef.current).length > 0 ? restRef.current : null;
    void navigate(pathname + search, { replace: true, state: kept });
  }, [isNews, navigate, pathname, search]);

  const saved = upload?.saved;
  // Not so while another photo, chosen since, is still to be saved.
  const settled = upload?.change === null;
  useEffect(() => {
    if (!saved) return;
    onSaved(saved.cover_url);
    if (settled) setEnded(saved.cover_url ? 'added' : 'removed');
    coverUploads.shown(slug);
  }, [saved, settled, slug, onSaved]);

  const failed = !!upload?.error;
  // The buttons stay while a photo is sent again, so that focus does too.
  const open = failed || (retrying && !!upload?.sending);
  const removing = upload?.change === 'remove';
  const undone = removing ? 'photo wasn’t removed.' : 'photo didn’t upload.';
  const busy = removing ? 'Removing your photo…' : 'Adding your photo…';
  const done = news && NEWS[news];
  let text = '';
  if (done && open) text = `${done}, but the ${undone}`;
  else if (done) text = `${done}.${upload ? ` ${busy}` : ''}`;
  else if (open) text = `The ${undone}`;
  else if (upload) text = busy;
  else if (ended) text = ENDED[ended];
  else if (news === 'nothing') text = 'You didn’t change anything.';

  const textRef = useRef<HTMLParagraphElement>(null);
  const saidRef = useRef<string | null>(null);
  useEffect(() => {
    // Read out by the focus at first, by the live region from then on.
    if (saidRef.current === null) {
      if (news) textRef.current?.focus({ preventScroll: true });
    } else if (saidRef.current !== text) announce(text);
    saidRef.current = text;
  }, [text, news, announce]);
  useEffect(() => {
    // The buttons have gone.
    if (saidRef.current && !open && ended && document.activeElement === document.body) {
      textRef.current?.focus({ preventScroll: true });
    }
  }, [open, ended]);

  if (!text) return null;

  const send = (change: CoverChange) => {
    setProblem(null);
    setRetrying(true);
    void coverUploads.send(slug, change).then(() => {
      setRetrying(false);
      if (coverUploads.get(slug)?.error) {
        const what = change === 'remove' ? 'wasn’t removed' : 'didn’t upload';
        announce(`The photo ${what}.`, 'assertive');
      }
    });
  };
  const unusable =
    !removing &&
    upload?.error instanceof EventRequestError &&
    (upload.error.code === 'invalid' || upload.error.status === 413);
  const why = problem ?? (unusable ? 'The server couldn’t use that photo.' : null);

  return (
    <div className="rounded-md border border-line-2 bg-surface-3 px-4 py-3">
      <p
        ref={textRef}
        tabIndex={-1}
        className="text-body-lg font-semibold text-ink focus:outline-none"
      >
        {text}
      </p>
      {open && upload && (
        <>
          {(why || failed) && (
            <p className="mt-0.5 text-body text-ink-2">{why ?? eventErrorText(upload.error)}</p>
          )}
          <div className="mt-3 flex flex-wrap gap-2">
            {unusable ? (
              <PhotoButton
                onPick={send}
                onRefuse={setProblem}
                className={buttonClassNames('primary', 'md', 'min-h-11')}
              >
                Choose another
              </PhotoButton>
            ) : (
              <Button
                className="min-h-11"
                onClick={() => upload.change && send(upload.change)}
                loading={upload.sending}
                loadingText={removing ? 'Removing…' : 'Adding…'}
              >
                Try again
              </Button>
            )}
            {!upload.sending && (
              <Button
                variant="ghost"
                className="min-h-11"
                onClick={() => {
                  setEnded(removing ? 'kept' : hasPhoto ? 'notNew' : 'skipped');
                  coverUploads.drop(slug);
                }}
              >
                {removing ? 'Keep the photo' : 'Skip the photo'}
              </Button>
            )}
          </div>
        </>
      )}
    </div>
  );
}
