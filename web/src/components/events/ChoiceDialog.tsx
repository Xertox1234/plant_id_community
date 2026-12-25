import { useId, useState } from 'react';
import Button from '../ui/Button';
import EventDialog from './EventDialog';
import RadioCard from './RadioCard';

export interface Choice<T extends string> {
  value: T;
  label: string;
  hint?: string;
}

interface ChoiceDialogProps<T extends string> {
  title: string;
  /** The first is chosen to begin with. */
  options: Choice<T>[];
  onChoose: (value: T) => void;
  onClose: () => void;
}

/** Asks which of a few things the host means. Open while it is mounted. */
export default function ChoiceDialog<T extends string>({
  title,
  options,
  onChoose,
  onClose,
}: ChoiceDialogProps<T>) {
  const name = useId();
  const [chosen, setChosen] = useState(options[0].value);
  return (
    <EventDialog open title={title} onClose={onClose}>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          onChoose(chosen);
        }}
      >
        <fieldset className="mt-4 flex flex-col gap-2">
          <legend className="sr-only">{title}</legend>
          {options.map(({ value, label, hint }) => (
            <RadioCard
              key={value}
              name={name}
              value={value}
              label={label}
              hint={hint}
              checked={chosen === value}
              onChange={() => setChosen(value)}
            />
          ))}
        </fieldset>
        <div className="mt-6 flex flex-wrap justify-end gap-2">
          <Button variant="outline" className="min-h-11" onClick={onClose}>
            Back
          </Button>
          <Button type="submit" className="min-h-11">
            Continue
          </Button>
        </div>
      </form>
    </EventDialog>
  );
}
