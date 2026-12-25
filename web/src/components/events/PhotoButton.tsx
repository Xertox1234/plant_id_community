import { useRef, type ChangeEvent, type ReactNode, type Ref } from 'react';
import { COVER_ACCEPT, coverProblem } from '../../utils/eventCover';

interface PhotoButtonProps {
  onPick: (file: File) => void;
  /** Takes what is wrong with a file that cannot be used. */
  onRefuse: (problem: string) => void;
  className: string;
  ref?: Ref<HTMLButtonElement>;
  children: ReactNode;
}

/** Opens the file picker and hands over a file the server would take. */
export default function PhotoButton({
  onPick,
  onRefuse,
  className,
  ref,
  children,
}: PhotoButtonProps) {
  const inputRef = useRef<HTMLInputElement>(null);
  const change = (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    // Or picking the same file again would change nothing.
    e.target.value = '';
    if (!file) return;
    const problem = coverProblem(file);
    if (problem) onRefuse(problem);
    else onPick(file);
  };
  return (
    <>
      <input
        ref={inputRef}
        type="file"
        accept={COVER_ACCEPT}
        hidden
        data-testid="event-photo-input"
        onChange={change}
      />
      <button
        ref={ref}
        type="button"
        onClick={() => inputRef.current?.click()}
        className={className}
      >
        {children}
      </button>
    </>
  );
}
