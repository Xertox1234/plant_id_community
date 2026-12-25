/**
 * What the host sees at the top of their event: that it has just gone live, and
 * how its photo is doing. The photo is sent after the event is, so it can fail
 * on its own; it is then still here to send again.
 */
import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import PhotoButton from './PhotoButton';
import Button from '../ui/Button';
import { buttonClassNames } from '../ui/buttonStyles';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import type { EventChange } from '../../hooks/useEvents';
import { EventRequestError } from '../../services/eventsService';
import { coverUploads } from '../../utils/eventCover';
import { eventErrorText } from '../../utils/eventErrors';
import type { JustPublished } from '../../types/events';

interface EventPhotoNoticeProps {
  slug: string;
  onEventChange: (change: EventChange) => void;
}

export default function EventPhotoNotice({ slug, onEventChange }: EventPhotoNoticeProps) {
  const announce = useAnnounce();
  const navigate = useNavigate();
  const { pathname, search, state } = useLocation();
  const upload = useSyncExternalStore(coverUploads.subscribe, () => coverUploads.get(slug));
  const [published] = useState(!!(state as JustPublished | null)?.published);
  const [ended, setEnded] = useState<'saved' | 'skipped' | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [retrying, setRetrying] = useState(false);

  // It is news once: not after a reload, nor on the way back here.
  const isNews = !!(state as JustPublished | null)?.published;
  useEffect(() => {
    if (isNews) void navigate(pathname + search, { replace: true, state: null });
  }, [isNews, navigate, pathname, search]);

  const saved = upload?.saved;
  useEffect(() => {
    if (!saved) return;
    onEventChange((event) => ({ ...event, cover_url: saved.cover_url }));
    setEnded('saved');
    coverUploads.drop(slug);
  }, [saved, slug, onEventChange]);

  const failed = !!upload?.error;
  // The buttons stay while a photo is sent again, so that focus does too.
  const open = failed || (retrying && !!upload?.sending);
  let text = '';
  if (published) {
    if (open) text = 'Your event is live, but the photo didn’t upload.';
    else text = `Your event is live.${upload ? ' Adding your photo…' : ''}`;
  } else if (open) text = 'The photo didn’t upload.';
  else if (upload) text = 'Adding your photo…';
  else if (ended) text = ended === 'saved' ? 'Your photo is added.' : 'No photo added.';

  const textRef = useRef<HTMLParagraphElement>(null);
  const saidRef = useRef<string | null>(null);
  useEffect(() => {
    // Read out by the focus at first, by the live region from then on.
    if (saidRef.current === null) {
      if (published) textRef.current?.focus({ preventScroll: true });
    } else if (saidRef.current !== text) announce(text);
    saidRef.current = text;
  }, [text, published, announce]);
  useEffect(() => {
    // The buttons have gone.
    if (saidRef.current && !open && ended && document.activeElement === document.body) {
      textRef.current?.focus({ preventScroll: true });
    }
  }, [open, ended]);

  if (!text) return null;

  const send = (file: File) => {
    setProblem(null);
    setRetrying(true);
    void coverUploads.send(slug, file).then(() => {
      setRetrying(false);
      if (coverUploads.get(slug)?.error) announce('The photo didn’t upload.', 'assertive');
    });
  };
  const unusable =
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
                onClick={() => upload.file && send(upload.file)}
                loading={upload.sending}
                loadingText="Adding…"
              >
                Try again
              </Button>
            )}
            {!upload.sending && (
              <Button
                variant="ghost"
                className="min-h-11"
                onClick={() => {
                  setEnded('skipped');
                  coverUploads.drop(slug);
                }}
              >
                Skip the photo
              </Button>
            )}
          </div>
        </>
      )}
    </div>
  );
}
