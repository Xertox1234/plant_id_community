import {
  Camera,
  ScanSearch,
  MessagesSquare,
  BookOpen,
  ArrowRight,
  type LucideIcon,
} from 'lucide-react';
import { Link } from 'react-router-dom';
import ButtonLink from '../components/ui/ButtonLink';
import ExampleCaseCard from '../components/home/ExampleCaseCard';
import HomeActivity from '../components/home/HomeActivity';
import { useAuth } from '../contexts/AuthContext';

interface VisitStage {
  stage: string;
  title: string;
  body: string;
  /** Optional: a stage with no page of its own (the result of Intake) links nowhere. */
  href?: string;
  action?: string;
  Icon: LucideIcon;
  /** A photo of this stage of the example plant's visit; decorative, the text carries it. */
  photo: string;
}

const VISIT: VisitStage[] = [
  {
    stage: 'Intake',
    title: 'Bring in a photo',
    body: 'A clear shot of the whole plant, or of the leaf that worries you.',
    href: '/identify',
    action: 'Identify a plant',
    Icon: Camera,
    photo: '/home/stage-intake.webp',
  },
  {
    stage: 'Name',
    title: 'Find out what it is',
    body: 'Your photo is matched against plant identification databases, and you get the closest species with its common names.',
    Icon: ScanSearch,
    photo: '/home/stage-name.webp',
  },
  {
    stage: 'Second opinion',
    title: 'Ask people who grow it',
    body: 'Post the photo in the forum. Other growers tell you what worked for theirs.',
    href: '/forum',
    action: 'Browse the forum',
    Icon: MessagesSquare,
    photo: '/home/stage-opinion.webp',
  },
  {
    stage: 'Aftercare',
    title: 'Read up on its care',
    body: 'Guides on light, watering and repotting, written for plants that live indoors.',
    href: '/blog',
    action: 'Read the blog',
    Icon: BookOpen,
    photo: '/home/stage-aftercare.webp',
  },
];

/**
 * HomePage Component
 *
 * Home follows one example plant through a visit to the clinic: the hero
 * pairs the pitch with an example case file, and the section below walks the
 * same visit stage by stage, each stage linking to the page that does it.
 * Signed-in visitors also get their activity feed (todo 315) directly under
 * the hero; an anonymous visitor mounts nothing extra and fetches nothing.
 */
export default function HomePage() {
  const { user, isAuthenticated, isLoading } = useAuth();

  return (
    <div className="mx-auto flex w-full max-w-6xl flex-col gap-16 px-gutter py-8 sm:px-6 lg:gap-24 lg:px-10 lg:pb-14 lg:pt-8">
      <section
        aria-labelledby="home-title"
        className="home-hero relative grid items-center gap-10 lg:grid-cols-[1.08fr_0.92fr] lg:gap-14"
      >
        <div className="flex flex-col items-start gap-5">
          <h1 id="home-title" className="home-headline text-balance text-ink">
            Bring your plant to the clinic.
          </h1>
          <p className="max-w-[34rem] text-pretty text-lead text-ink-2">
            Take a photo and Houseplant MD tells you what you are growing. If it looks unwell, the
            growers in our forum help you work out what it needs.
          </p>
          <div className="mt-1 flex w-full flex-col gap-2.5 sm:w-auto sm:flex-row">
            <ButtonLink to="/identify" variant="primary" size="lg">
              Identify a plant
            </ButtonLink>
            <ButtonLink to="/forum" variant="ghost" size="lg">
              Ask the forum
            </ButtonLink>
          </div>
          {!isAuthenticated && (
            <p className="w-full text-center text-body-sm text-ink-3 sm:w-auto sm:text-left">
              Identifying a plant needs a free account.
            </p>
          )}
        </div>
        <div className="flex justify-start lg:justify-end">
          <ExampleCaseCard />
        </div>
      </section>

      {/* Logged-in only. Deliberately below the hero and above the visit
          section: a returning member gets their own activity first, while the
          evergreen "what this site is" content stays reachable for both
          audiences. The parent is `gap-*` (not `space-y-*`), so inserting a
          child here cannot shift a sibling's margin — see docs/rules/react.md.

          `!isLoading` matters, not just `isAuthenticated`: AuthProvider seeds
          `user` from sessionStorage BEFORE verifying with the backend, so a
          visitor whose session has since expired would otherwise mount this,
          fire both requests, and flash the previous session's stats before
          verification unmounts it.

          `key={user?.id}` matters because `isAuthenticated` is `!!user` — it
          stays `true` across an identity change, so React would reuse the
          instance and HomeActivity's mount-once effect would never refetch.
          `revalidateIdentity()` swaps the user on tab focus precisely to catch
          a cookie-jar switch (todo 297, live prod incident 2026-08-13); without
          this key the header would update to account B while "Your season"
          still showed account A's numbers. */}
      {!isLoading && isAuthenticated && <HomeActivity key={user?.id} />}

      <section aria-labelledby="home-visit" className="flex flex-col gap-10 xl:gap-12">
        <div className="grid gap-4 md:grid-cols-2 md:items-end md:gap-10">
          <h2 id="home-visit" className="gt-h1 text-balance text-ink md:text-hero">
            What a visit looks like
          </h2>
          <p className="max-w-[30rem] text-body-lg text-ink-2">
            The same plant, start to finish. Use any stage on its own, or all four in order.
          </p>
        </div>
        <ol className="relative grid max-w-3xl xl:max-w-none xl:grid-cols-4 xl:gap-8">
          {VISIT.map((s) => (
            <VisitEntry key={s.stage} {...s} />
          ))}
        </ol>
      </section>

      <section
        aria-labelledby="home-close"
        className="canopy-card flex flex-col items-start gap-5 rounded-lg p-6 sm:p-8 md:p-10 lg:flex-row lg:items-center lg:justify-between"
      >
        <div>
          <h2 id="home-close" className="gt-h1 text-balance text-ink">
            Got a plant that needs looking at?
          </h2>
          <p className="mt-2 max-w-[36rem] text-body-lg text-ink-2">
            {isAuthenticated
              ? 'Start with a photo. The forum is there when the answer needs a person.'
              : 'Make a free account to identify plants, keep a record of your garden and post in the forum.'}
          </p>
        </div>
        <div className="flex w-full flex-none flex-col gap-2.5 sm:w-auto sm:flex-row">
          {isAuthenticated ? (
            <ButtonLink to="/identify" variant="primary" size="lg">
              Identify a plant
            </ButtonLink>
          ) : (
            <>
              <ButtonLink to="/signup" variant="primary" size="lg">
                Create an account
              </ButtonLink>
              <ButtonLink to="/login" variant="ghost" size="lg">
                Log in
              </ButtonLink>
            </>
          )}
        </div>
      </section>
    </div>
  );
}

function VisitEntry({ stage, title, body, href, action, Icon, photo }: VisitStage) {
  return (
    <li className="home-visit-entry relative grid grid-cols-[2.75rem_1fr] gap-4 pb-10 last:pb-0 xl:grid-cols-1 xl:grid-rows-[auto_1fr] xl:pb-0">
      <span
        aria-hidden="true"
        className="relative z-[1] flex h-11 w-11 items-center justify-center rounded-pill border border-line-2 bg-surface text-secondary"
      >
        <Icon className="h-5 w-5" />
      </span>
      <div className="flex flex-col items-start pt-1.5 xl:pt-0">
        <img
          src={photo}
          alt=""
          width={640}
          height={640}
          loading="lazy"
          className="mb-4 aspect-[16/10] w-full max-w-[34rem] rounded-md border border-line object-cover xl:aspect-[4/3]"
        />
        <p className="text-body-sm font-semibold text-ink-2">{stage}</p>
        <h3 className="gt-h2 mt-1 text-ink">{title}</h3>
        <p className="mb-2 mt-2 max-w-[34rem] text-body-lg text-ink-2">{body}</p>
        {href && action && (
          <Link
            to={href}
            className="group -mx-2 inline-flex items-center gap-1.5 rounded-md px-2 py-1 text-body font-semibold text-primary underline-offset-4 hover:underline focus:outline-none focus-visible:no-underline focus-visible:ring-2 focus-visible:ring-secondary xl:mt-auto"
          >
            {action}
            <ArrowRight
              className="h-4 w-4 transition-transform group-hover:translate-x-0.5"
              aria-hidden="true"
            />
          </Link>
        )}
      </div>
    </li>
  );
}
