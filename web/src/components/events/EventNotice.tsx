import type { ReactNode } from 'react';

interface EventNoticeProps {
  title: string;
  text: string;
  headingLevel?: 1 | 2;
  children?: ReactNode;
}

/** Stands in for an event that is not there or did not load. */
export default function EventNotice({ title, text, headingLevel = 1, children }: EventNoticeProps) {
  const Heading = `h${headingLevel}` as const;
  return (
    <div className="flex flex-col items-center rounded-lg border border-dashed border-line-2 px-6 py-12 text-center">
      <Heading className="gt-h2 text-balance text-ink">{title}</Heading>
      <p className="mt-2 max-w-sm text-balance text-body-lg text-ink-2">{text}</p>
      {children && <div className="mt-5">{children}</div>}
    </div>
  );
}
