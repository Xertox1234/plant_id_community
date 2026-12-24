/**
 * Authentication & User Types
 */

/**
 * User model (from Django backend)
 */
export interface User {
  id: number;
  email: string;
  username?: string;
  name?: string; // Full name (may be used instead of first_name/last_name)
  display_name?: string; // Display name for forum/posts
  first_name?: string;
  last_name?: string;
  trust_level?: 'new' | 'basic' | 'trusted' | 'veteran' | 'expert';
  date_joined?: string;
  is_active?: boolean;
  is_staff?: boolean; // Django staff user
  is_moderator?: boolean; // Forum moderator
}

/**
 * The signed-in user's own profile, as GET /api/v1/auth/user/ returns it
 * (backend UserProfileSerializer). Only the fields the profile page uses.
 */
export interface UserProfile {
  id: number;
  username: string;
  email: string;
  first_name: string;
  last_name: string;
  display_name: string;
  bio: string;
  location: string;
  website: string;
  /** Account-wide master switches (todo 620, docs/notifications-policy.md).
   * Optional: a backend on another deploy may not send them. */
  email_notifications?: boolean;
  forum_notifications?: boolean;
  /** Off stops new email click and blog view records for this account
   * (todo 701). Optional for the same deploy-skew reason. */
  usage_records?: boolean;
  /** Notices about event dates the member is attending, on by default.
   * Optional for the same deploy-skew reason. */
  event_push_notifications?: boolean;
  event_email_notifications?: boolean;
}

/** The account-wide switches on the Settings page: the two notification
 * master switches (todo 620) and the usage-records switch (todo 701). */
export type MasterNotificationSwitch =
  'email_notifications' | 'forum_notifications' | 'usage_records';

export type EventNotificationSwitch = 'event_push_notifications' | 'event_email_notifications';

/** Every on/off choice the Settings page saves on the account. */
export type AccountSwitch = MasterNotificationSwitch | EventNotificationSwitch;

/**
 * The fields the web profile page may change via PATCH /api/v1/auth/user/update/.
 * Email is deliberately absent: changing it needs re-verification, which the
 * backend does not do yet.
 */
export type ProfileUpdate = Partial<
  Pick<UserProfile, 'first_name' | 'last_name' | 'bio' | 'location' | 'website'>
>;

/** Every field PATCH /api/v1/auth/user/update/ takes from the web: the profile
 * form's, plus the Settings page's account switches (todo 620). */
export type AccountUpdate = ProfileUpdate & Partial<Record<AccountSwitch, boolean>>;

/**
 * The signed-in user's forum totals from GET /api/v1/auth/me/dashboard-stats/.
 * "This month" is the last 30 days. `total_posts` / `posts_this_month` count
 * REPLIES only (todo 439): an opening post is already one of the topics. The
 * wire names predate that decision.
 */
export interface DashboardForumStats {
  total_topics: number;
  total_posts: number;
  topics_this_month: number;
  posts_this_month: number;
}

/**
 * One `recent_activity` entry: a topic the user started or a reply they wrote.
 * `url` is a web forum path (`/forum/{boardId}-{slug}/{topicId}-{slug}`).
 */
export interface DashboardActivityItem {
  type: 'forum_topic' | 'forum_post';
  title: string;
  description: string;
  timestamp: string;
  url: string;
}

/**
 * GET /api/v1/auth/me/dashboard-stats/. Forum data only: todo 411 removed the
 * plant block (plant_stats, plant_identification activity, total_activity_score)
 * because nothing writes the tables it read.
 */
export interface DashboardStats {
  forum_stats: DashboardForumStats;
  recent_activity: DashboardActivityItem[];
}

/**
 * Login credentials
 */
export interface LoginCredentials {
  email: string;
  password: string;
  /** Sent as true once the person ticks the box the server asked for (428). */
  accepted_terms?: boolean;
}

/**
 * Signup data (matches frontend form)
 */
export interface SignupData {
  username: string;
  first_name: string;
  last_name: string;
  email: string;
  password: string;
  confirmPassword?: string; // Optional for frontend validation
  /** Age and policy consent; the backend refuses sign-up unless this is JSON `true`. */
  accepted_terms: true;
}

/**
 * Authentication response
 */
export interface AuthResponse {
  user: User;
  token?: string;
}

/**
 * Authentication error codes for categorization
 */
export enum AuthErrorCode {
  INVALID_CREDENTIALS = 'INVALID_CREDENTIALS',
  EMAIL_EXISTS = 'EMAIL_EXISTS',
  NETWORK_ERROR = 'NETWORK_ERROR',
  VALIDATION_ERROR = 'VALIDATION_ERROR',
  SESSION_EXPIRED = 'SESSION_EXPIRED',
  RATE_LIMITED = 'RATE_LIMITED',
  /** The account must accept the current policy version before it gets a session. */
  CONSENT_REQUIRED = 'CONSENT_REQUIRED',
  UNKNOWN = 'UNKNOWN',
}

/**
 * Structured authentication error
 * Provides better debugging and error tracking (Sentry integration)
 */
export interface AuthError {
  message: string;
  code: AuthErrorCode;
  details?: Record<string, unknown>;
}
