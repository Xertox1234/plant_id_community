import { useEffect, useRef, useState } from 'react';
import { ImagePlus } from 'lucide-react';
import PhotoButton from './PhotoButton';
import Button from '../ui/Button';
import { buttonClassNames } from '../ui/buttonStyles';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useObjectUrl } from '../../hooks/useObjectUrl';
import { coverSizeProblem } from '../../utils/eventCover';

interface EventPhotoFieldProps {
  photo: File | null;
  onChange: (photo: File | null) => void;
}

/** The event form's photo: chosen, looked at and taken off again. It is sent later. */
export default function EventPhotoField({ photo, onChange }: EventPhotoFieldProps) {
  const announce = useAnnounce();
  const url = useObjectUrl(photo);
  const [problem, setProblem] = useState<string | null>(null);

  const pick = (file: File | null) => {
    setProblem(null);
    onChange(file);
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
  const hadRef = useRef(photo !== null);
  useEffect(() => {
    if (hadRef.current === (photo !== null)) return;
    hadRef.current = photo !== null;
    if (document.activeElement === document.body) buttonRef.current?.focus({ preventScroll: true });
  }, [photo]);

  return (
    <div className="self-start lg:sticky lg:top-24">
      {photo ? (
        <>
          <div className="aspect-video w-full overflow-hidden rounded-md bg-surface-2">
            {url && (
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
            <Button size="sm" variant="ghost" className="min-h-11" onClick={() => pick(null)}>
              Remove
            </Button>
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
      {problem && <p className="mt-2 text-body-sm font-medium text-error">{problem}</p>}
    </div>
  );
}
