import { Check, X } from 'lucide-react';
import Button from '../ui/Button';
import type { Reply } from '../../types/events';

const REPLIES = [
  ['attending', 'Attending', Check],
  ['not_attending', 'Not attending', X],
] as const;

interface ReplyButtonsProps {
  /** The viewer's reply, or the one now being sent. */
  reply: Reply | null;
  signedIn: boolean;
  onReply: (reply: Reply) => void;
}

/** Attending or not attending, for one date. */
export default function ReplyButtons({ reply, signedIn, onReply }: ReplyButtonsProps) {
  return (
    <div className="grid grid-cols-2 gap-2">
      {REPLIES.map(([value, label, Icon]) => {
        const mine = reply === value;
        const look = !mine
          ? ''
          : value === 'attending'
            ? 'border-ok! bg-ok/15'
            : 'border-ink-3! bg-surface-3';
        return (
          <Button
            key={value}
            aria-pressed={signedIn ? mine : undefined}
            variant={value === 'attending' && !reply ? 'primary' : 'outline'}
            className={`min-h-11 px-2! text-body-lg! active:opacity-80 ${look}`}
            onClick={() => onReply(value)}
          >
            {mine && (
              <Icon
                aria-hidden="true"
                className={`mr-1.5 h-4 w-4 flex-none ${value === 'attending' ? 'text-ok' : ''}`}
              />
            )}
            {label}
          </Button>
        );
      })}
    </div>
  );
}
