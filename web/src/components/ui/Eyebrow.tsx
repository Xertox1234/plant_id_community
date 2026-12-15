// web/src/components/ui/Eyebrow.tsx
import type { ReactNode } from 'react';

export interface EyebrowProps {
  children: ReactNode;
  className?: string;
  /** Render as a heading when the eyebrow titles a section (audit F135). */
  as?: 'p' | 'h2';
  id?: string;
}

export default function Eyebrow({ children, className = '', as: Tag = 'p', id }: EyebrowProps) {
  return (
    <Tag
      id={id}
      className={`font-sans font-semibold uppercase text-ink-3 text-micro leading-[1.4] tracking-[0.66px] ${className}`}
    >
      {children}
    </Tag>
  );
}
