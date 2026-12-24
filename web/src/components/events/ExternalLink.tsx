import { ExternalLink as Icon } from 'lucide-react';

interface ExternalLinkProps {
  /** Checked by `safeExternalUrl`. */
  url: string;
  /** What it is for; the site is always named too. */
  children?: string;
}

/** A member's link, named by the site it really goes to. */
export default function ExternalLink({ url, children }: ExternalLinkProps) {
  const site = new URL(url).hostname;
  return (
    <a
      href={url}
      target="_blank"
      rel="noopener noreferrer nofollow ugc"
      className="inline-flex min-h-11 max-w-full items-center gap-1.5 rounded-xs text-body font-medium text-primary underline underline-offset-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80 sm:min-h-0"
    >
      <span className="min-w-0 [overflow-wrap:anywhere]">
        {children ? `${children} (${site})` : site}
        <span className="sr-only"> (opens in a new tab)</span>
      </span>
      <Icon className="h-3.5 w-3.5 flex-none" aria-hidden="true" />
    </a>
  );
}
