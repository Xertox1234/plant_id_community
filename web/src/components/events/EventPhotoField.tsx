import { useEffect, useRef, useState } from 'react';
import { ImagePlus } from 'lucide-react';
import PhotoButton from './PhotoButton';
import Button from '../ui/Button';
import { buttonClassNames } from '../ui/buttonStyles';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useObjectUrl } from '../../hooks/useObjectUrl';
import { coverSizeProblem, type CoverChange } from '../../utils/eventCover';

interface EventPhotoFieldProps {
  /** What is to become of the photo when the form is sent; null leaves it. */
  photo: CoverChange | null;
  /** The address of the one the event has. */
  saved?: string | null;
  onChange: (photo: CoverChange | null) => void;
}

/** The event form's photo: chosen, looked at and taken off again. It is sent later. */
export default function EventPhotoField({ photo, saved = null, onChange }: EventPhotoFieldProps) {
  const announce = useAnnounce();
  const file = photo instanceof File ? photo : null;
  const url = useObjectUrl(file);
  const [problem, setProblem] = useState<string | null>(null);

  const pick = (change: CoverChange | null) => {
    setProblem(null);
    onChange(change);
  };
  /** The photo there was stays, unless it is the one that is wrong. */
  const refuse = (text: string) => {
    setProblem(text);
    announce(text, 'assertive');
  };
  const giveUp = (text: string) => {
    onChange(null);
    refuse(text);
  };

  // Choosing or removing takes the pressed button away.
  const buttonRef = useRef<HTMLButtonElement>(null);
  const photoRef = useRef(photo);
  useEffect(() => {
    if (photoRef.current === photo) return;
    photoRef.current = photo;
    if (document.activeElement === document.body) buttonRef.current?.focus({ preventScroll: true });
  }, [photo]);

  const keepOld = (
    <Button size="sm" variant="ghost" className="min-h-11" onClick={() => pick(null)}>
      Keep the old photo
    </Button>
  );

  return (
    <div className="self-start lg:sticky lg:top-24">
      {file || (saved && !photo) ? (
        <>
          <div className="aspect-video w-full overflow-hidden rounded-md bg-surface-2">
            {!file && saved && <img src={saved} alt="" className="h-full w-full object-cover" />}
            {file && url && (
              <img
                src={url}
                alt=""
                className="h-full w-full object-cover"
                onLoad={(e) => {
                  const { naturalWidth, naturalHeight } = e.currentTarget;
                  const tooBig = coverSizeProblem(naturalWidth, naturalHeight);
                  if (tooBig) giveUp(tooBig);
                }}
                onError={() => giveUp('That photo can’t be opened. Pick another one.')}
              />
            )}
          </div>
          <div className="mt-2.5 flex gap-2">
            <PhotoButton
              ref={buttonRef}
              onPick={pick}
              onRefuse={refuse}
              className={buttonClassNames('secondary', 'sm', 'min-h-11')}
            >
              Change photo
            </PhotoButton>
            {file && saved ? (
              keepOld
            ) : (
              <Button
                size="sm"
                variant="ghost"
                className="min-h-11"
                onClick={() => pick(file ? null : 'remove')}
              >
                Remove
              </Button>
            )}
          </div>
        </>
      ) : (
        <PhotoButton
          ref={buttonRef}
          onPick={pick}
          onRefuse={refuse}
          className="flex aspect-video w-full flex-col items-center justify-center gap-2 rounded-md border border-dashed border-line-2 bg-surface-2/60 px-4 text-ink-2 hover:bg-surface-2 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
        >
          <ImagePlus className="h-7 w-7" strokeWidth={1.5} aria-hidden="true" />
          <span className="text-body font-semibold">Add a photo</span>
          <span className="text-balance text-body-sm text-ink-3">
            Optional. JPEG, PNG, GIF or WebP, up to 10 MB
          </span>
        </PhotoButton>
      )}
      {photo === 'remove' && <div className="mt-2.5">{keepOld}</div>}
      {problem && <p className="mt-2 text-body-sm font-medium text-error">{problem}</p>}
    </div>
  );
}
