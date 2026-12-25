import { SkeletonBlock, SkeletonStatus } from '../forum/ForumSkeleton';

/** The event form while what it needs is loading. */
export default function EventFormSkeleton() {
  return (
    <SkeletonStatus label="Loading the form">
      <div className="mt-7 grid gap-x-10 gap-y-7 lg:grid-cols-[320px_minmax(0,1fr)]">
        <SkeletonBlock rounded="md" className="aspect-video w-full" />
        <div className="flex flex-col gap-5">
          {[0, 1, 2, 3].map((i) => (
            <div key={i}>
              <SkeletonBlock className="h-4 w-24" />
              <SkeletonBlock rounded="sm" className="mt-2 h-11 w-full" />
            </div>
          ))}
        </div>
      </div>
    </SkeletonStatus>
  );
}
