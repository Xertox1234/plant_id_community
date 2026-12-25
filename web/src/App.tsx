import { lazy, Suspense } from 'react';
import { Routes, Route } from 'react-router-dom';
import RootLayout from './layouts/RootLayout';
import ProtectedLayout from './layouts/ProtectedLayout';
import LoadingSpinner from './components/ui/LoadingSpinner';

// Eagerly load critical routes (HomePage, LoginPage, SignupPage)
import HomePage from './pages/HomePage';
import LoginPage from './pages/auth/LoginPage';
import SignupPage from './pages/auth/SignupPage';
// Eager: the panel must not wait on a chunk inside the card → panel View Transition.
import PlantPanel from './pages/myPlants/PlantPanel';

// Lazy load non-critical routes for better initial load performance
const IdentifyPage = lazy(() => import('./pages/IdentifyPage'));
const EventsPage = lazy(() => import('./pages/events/EventsPage'));
const CreateEventPage = lazy(() => import('./pages/events/CreateEventPage'));
const EditEventPage = lazy(() => import('./pages/events/EditEventPage'));
const EventPage = lazy(() => import('./pages/events/EventPage'));
const BlogListPage = lazy(() => import('./pages/BlogListPage'));
const BlogDetailPage = lazy(() => import('./pages/BlogDetailPage'));
const BlogPreview = lazy(() => import('./pages/BlogPreview'));
const NewsletterLinkPage = lazy(() => import('./pages/NewsletterLinkPage'));
const CategoryListPage = lazy(() => import('./pages/forum/CategoryListPage'));
const ThreadListPage = lazy(() => import('./pages/forum/ThreadListPage'));
const ThreadDetailPage = lazy(() => import('./pages/forum/ThreadDetailPage'));
const NewThreadPage = lazy(() => import('./pages/forum/NewThreadPage'));
const SearchPage = lazy(() => import('./pages/forum/SearchPage'));
const UserProfilePage = lazy(() => import('./pages/forum/UserProfilePage'));
const MessagesPage = lazy(() => import('./pages/forum/MessagesPage'));
const ConversationPage = lazy(() => import('./pages/forum/ConversationPage'));
const ProfilePage = lazy(() => import('./pages/ProfilePage'));
const MyPlantsPage = lazy(() => import('./pages/myPlants/MyPlantsPage'));
const CarePage = lazy(() => import('./pages/myPlants/CarePage'));
const SettingsPage = lazy(() => import('./pages/SettingsPage'));
const DiseaseDiagnosePage = lazy(() => import('./pages/diagnosis/DiseaseDiagnosePage'));
const GoogleCallbackPage = lazy(() => import('./pages/auth/GoogleCallbackPage'));
const FinishSignupPage = lazy(() => import('./pages/auth/FinishSignupPage'));
const UnsubscribePage = lazy(() => import('./pages/UnsubscribePage'));
const VerifyEmailPage = lazy(() => import('./pages/VerifyEmailPage'));
const ThemePreviewPage = lazy(() => import('./pages/debug/ThemePreviewPage'));
const PrivacyPage = lazy(() => import('./pages/legal/PrivacyPage'));
const TermsPage = lazy(() => import('./pages/legal/TermsPage'));
const DeleteAccountPage = lazy(() => import('./pages/account/DeleteAccountPage'));
const ConfirmDeleteAccountPage = lazy(() => import('./pages/account/ConfirmDeleteAccountPage'));
const NotFoundPage = lazy(() => import('./pages/NotFoundPage'));

/**
 * App Component
 *
 * Root application component with routing configuration.
 * - RootLayout: Renders routes inside the Canopy AppShell (sidebar, topbar, right rail)
 * - ProtectedLayout: Wraps protected routes, redirects to login if not authenticated
 * - Lazy loading: Non-critical routes load on-demand to reduce initial bundle size
 */
function App() {
  return (
    <Suspense fallback={<LoadingSpinner />}>
      <Routes>
        {/* DEV-only debug routes (no layout) */}
        {import.meta.env.DEV && <Route path="/debug/theme" element={<ThemePreviewPage />} />}

        {/* Public routes with shared layout */}
        <Route element={<RootLayout />}>
          {/* Critical routes (eagerly loaded) */}
          <Route path="/" element={<HomePage />} />
          <Route path="/login" element={<LoginPage />} />
          <Route path="/signup" element={<SignupPage />} />

          {/* OAuth landing page — public: the backend redirect arrives here
              before SPA auth state exists, so it must not sit behind ProtectedLayout. */}
          <Route path="/auth/google/callback" element={<GoogleCallbackPage />} />

          {/* Google sign-up consent step — public: the visitor has no account yet. */}
          <Route path="/signup/finish" element={<FinishSignupPage />} />

          {/* Email unsubscribe link (todo 408) — public: the signed token in
              the URL is the credential, so it must work signed out. */}
          <Route path="/unsubscribe" element={<UnsubscribePage />} />
          <Route path="/verify-email" element={<VerifyEmailPage />} />
          {/* Blog newsletter email links (todo 409) — public for the same
              reason: the signed token is the credential. */}
          <Route
            path="/newsletter/confirm"
            element={<NewsletterLinkPage key="confirm" action="confirm" />}
          />
          <Route
            path="/newsletter/unsubscribe"
            element={<NewsletterLinkPage key="unsubscribe" action="unsubscribe" />}
          />

          {/* Legal documents — public; the mobile app opens them in-app with ?lang= */}
          <Route path="/privacy" element={<PrivacyPage />} />
          <Route path="/terms" element={<TermsPage />} />

          {/* Account deletion — public: reachable without signing in; the emailed
              signed token is the credential for /confirm. */}
          <Route path="/delete-account" element={<DeleteAccountPage />} />
          <Route path="/delete-account/confirm" element={<ConfirmDeleteAccountPage />} />

          {/* Non-critical routes (lazy loaded) */}
          <Route path="/identify" element={<IdentifyPage />} />
          {/* An event opened from the list keeps it mounted: beside the event on wide
              screens, hidden under its page on narrow ones. */}
          <Route path="/events" element={<EventsPage />}>
            <Route path=":slug" element={<EventPage />} />
          </Route>
          <Route path="/blog" element={<BlogListPage />} />
          <Route path="/blog/:slug" element={<BlogDetailPage />} />
          <Route path="/blog/preview" element={<BlogPreview />} />
          <Route path="/forum/search" element={<SearchPage />} />
          {/* Safe against /forum/:categorySlug/:threadSlug despite React Router's
              static>dynamic ranking: board/thread URLs are always ID-prefixed
              (categoryPath => /forum/{id}-{slug}/...), so no real URL is ever
              /forum/users/<x> except this profile route. */}
          <Route path="/forum/users/:username" element={<UserProfilePage />} />
          <Route path="/forum" element={<CategoryListPage />} />
          <Route path="/forum/:categorySlug" element={<ThreadListPage />} />
          <Route path="/forum/:categorySlug/:threadSlug" element={<ThreadDetailPage />} />

          {/* Catch-all 404 — React Router ranks path="*" below every other match regardless of position; kept last for readability. */}
          <Route path="*" element={<NotFoundPage />} />
        </Route>

        {/* Protected routes - requires authentication */}
        <Route element={<ProtectedLayout />}>
          <Route element={<RootLayout />}>
            {/* Composing a thread requires auth (the API rejects anon writes). */}
            <Route path="/forum/new-thread" element={<NewThreadPage />} />
            {/* Ranks above the public /events/:slug. */}
            <Route path="/events/new" element={<CreateEventPage />} />
            <Route path="/events/:slug/edit" element={<EditEventPage />} />
            {/* Direct messages (todo 339) — the inbox and one thread per member;
                group threads (todo 350) share the page under a three-segment
                path that cannot collide with a username. */}
            <Route path="/messages" element={<MessagesPage />} />
            <Route path="/messages/group/:id" element={<ConversationPage />} />
            <Route path="/messages/:username" element={<ConversationPage />} />
            <Route path="/diagnose" element={<DiseaseDiagnosePage />} />
            {/* The open plant is a child route, so the grid stays mounted under its
                panel. /my-plants/care is a sibling: a static segment outranks
                :plantUuid, so it never opens as a plant called "care". */}
            <Route path="/my-plants" element={<MyPlantsPage />}>
              <Route path=":plantUuid" element={<PlantPanel />} />
            </Route>
            <Route path="/my-plants/care" element={<CarePage />} />
            <Route path="/profile" element={<ProfilePage />} />
            <Route path="/settings" element={<SettingsPage />} />
          </Route>
        </Route>
      </Routes>
    </Suspense>
  );
}

export default App;
