import { Link } from 'react-router-dom';
import { ChevronLeft } from 'lucide-react';
import PageMeta from '../../components/PageMeta';

/** Care (today, upcoming, done). A stub until slice 4 Task 6 fills it. */
export default function CarePage() {
  return (
    <div className="mx-auto max-w-3xl px-4 py-8 sm:px-6 lg:px-8">
      <PageMeta title="Care · Houseplant MD" />
      <Link
        to="/my-plants"
        className="inline-flex min-h-11 items-center gap-1 text-body-sm font-medium text-ink-2 hover:text-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary"
      >
        <ChevronLeft aria-hidden="true" className="h-4 w-4" />
        My Plants
      </Link>
      <h1 className="gt-h1 mt-2 text-ink md:text-hero">Care</h1>
    </div>
  );
}
