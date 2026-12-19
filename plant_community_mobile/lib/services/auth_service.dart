import 'dart:async';

import 'package:dio/dio.dart' show Options, Response;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../core/utils/log_redaction.dart';
import '../features/forum/services/forum_sync_store.dart'
    show forumSyncStoreProvider;
import '../features/forum/services/forum_unlock_store.dart'
    show forumUnlockStoreProvider;
import 'api_service.dart';
import 'firestore_service.dart'
    show
        firestoreOfflineCacheClearerProvider,
        firestorePendingWritesFlusherProvider;
import 'push_registration_service.dart';
import 'user_profile_service.dart';

part 'auth_service.g.dart';

/// Authentication state for the application
class AuthState {
  final User? firebaseUser;
  final String? jwtToken;
  final bool isLoading;
  final String? error;

  /// True when [error] is the token exchange's 409 with code
  /// `unverified_account`: a Django account holds this email but never
  /// verified it, so the sign-in cannot link to it. The one conflict the user
  /// can clear, so the error offers a password reset link. Cleared with
  /// [error].
  final bool unverifiedAccountConflict;

  /// True when the Firebase account's email is not verified yet, so the
  /// backend refuses the token exchange (403, todos 447/449/660). No screen
  /// watches it: the sign-in and register screens show the "Check your
  /// email" panel from their call's return value, and the launch exchange
  /// only shows [emailNotVerifiedMessage], which reads without it. Cleared
  /// by [copyWith], like [unverifiedAccountConflict]: a successful exchange
  /// or a new attempt ends it.
  final bool emailVerificationRequired;

  /// True when the token exchange answered 428 `consent_required`: this
  /// Firebase account has no Django account yet, and the server creates one
  /// only with `accepted_terms: true`. The app root shows the consent sheet
  /// for it ([AuthService.acceptTermsAndRetry], [AuthService.declineTerms]).
  /// Not the unverified-email 403: the server checks that first. Cleared by
  /// [copyWith], like the flags above.
  final bool consentRequired;

  /// True with [consentRequired] when the 428 was `policy_update_required`:
  /// the account exists and must accept a changed Privacy Policy and Terms.
  /// The sheet words it as an update, and declining signs out without
  /// deleting anything.
  final bool policyUpdate;

  const AuthState({
    this.firebaseUser,
    this.jwtToken,
    this.isLoading = false,
    this.error,
    this.unverifiedAccountConflict = false,
    this.emailVerificationRequired = false,
    this.consentRequired = false,
    this.policyUpdate = false,
  });

  bool get isAuthenticated => jwtToken != null;

  AuthState copyWith({
    User? firebaseUser,
    String? jwtToken,
    bool? isLoading,
    String? error,
  }) {
    return AuthState(
      firebaseUser: firebaseUser ?? this.firebaseUser,
      jwtToken: jwtToken ?? this.jwtToken,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

/// Shown for the 409 `unverified_account`: the address was registered on the
/// web and never confirmed, so sign-in will not link to it until its holder
/// proves the inbox (todo 446). Resetting the password, signing in on the web
/// and confirming the email unblocks it.
const accountConflictMessage =
    'An account with this email already exists and could not be linked to '
    'this sign-in. If it is yours, reset its password, sign in on the web '
    'and confirm your email, then try again.';

/// Any other 409: the email is tied to another sign-in, or held by several
/// accounts. A password reset would not help, so no link is offered.
const accountLinkFailedMessage =
    'This sign-in could not be linked to the existing account for this '
    'email.';

/// The token exchange's 403 for an unverified email (todo 660): the account
/// exists, and opening the link in the verification mail finishes the
/// sign-in. Client-side wording, not the backend's, so a backend rewording
/// cannot change what the user reads.
const emailNotVerifiedMessage =
    'Verify your email to finish signing in: open the link in the email we '
    'sent you.';

/// "I've verified" was tapped, but Firebase still reports the email
/// unverified.
const emailStillUnverifiedMessage =
    'Your email is not verified yet. Open the link in the email we sent, '
    'then try again.';

/// Fixed messages for failures with no mapped cause (todo 704, audit L8).
/// The exception's own text goes to the debug log only: a plugin or
/// platform message is not written for users, and can carry internals.
const signInFailedMessage = 'Sign in failed. Please try again.';
const googleSignInFailedMessage = 'Google sign in failed. Please try again.';
const appleSignInFailedMessage = 'Apple sign in failed. Please try again.';

/// Firebase's `account-exists-with-different-credential`: the email Apple
/// shared already signs in another way (Google or a password), and Firebase
/// keeps one account per email.
const appleAccountExistsMessage =
    'This email already has an account. Sign in the way you did before.';
const registrationFailedMessage = 'Registration failed. Please try again.';
const signOutFailedMessage = 'Sign out failed. Please try again.';

/// The minimum length of a new password: the Firebase Auth password policy
/// (Require enforcement, minimum 14, set in the console on 2026-11-19,
/// todo 715) and the web sign-up's own minimum. Firebase enforces it; the
/// sign-up form checks it locally to save a round trip.
const int minPasswordLength = 14;
const authFailedMessage = 'Something went wrong. Please try again.';

/// [AuthService.sendPasswordResetEmail] could not send for a reason that is
/// not the address.
const passwordResetFailedMessage =
    'Could not send the reset email. Please try again.';

/// Whether this device offers "Continue with Apple" (todo 717): iOS only.
/// App Store Guideline 4.8 asks for it on iOS, where Google sign-in is
/// offered; on Android the button is hidden (owner decision 2026-11-19), and
/// firebase_auth's native Apple flow refuses macOS.
bool appleSignInSupported([TargetPlatform? platform]) =>
    !kIsWeb && (platform ?? defaultTargetPlatform) == TargetPlatform.iOS;

/// How [AuthService.freshIdTokenAfterReauth] proves it is still the account
/// holder before an account deletion (Plan B task 10).
enum ReauthMethod { apple, google, password }

/// The re-auth method for an account with these linked sign-in methods
/// (`User.providerData` provider ids).
///
/// `apple.com` wins wherever Apple sign-in is offered ([appleSignInSupported],
/// [platform] defaulting to this device's): only a fresh Apple sign-in hands
/// back the authorization code that revokes the account's Apple tokens when
/// it is deleted (Guideline 5.1.1(v), todo 717). Then `google.com` wins over
/// `password` when both are linked, since it needs no typing and works for
/// an account whose password the user never set or forgot. `null` for
/// anything else (no other provider is offered by this app).
ReauthMethod? reauthMethodFor(
  Iterable<String> providerIds, {
  TargetPlatform? platform,
}) {
  final ids = providerIds.toSet();
  if (ids.contains(AppleAuthProvider.PROVIDER_ID) &&
      appleSignInSupported(platform)) {
    return ReauthMethod.apple;
  }
  if (ids.contains(GoogleAuthProvider.PROVIDER_ID)) return ReauthMethod.google;
  if (ids.contains(EmailAuthProvider.PROVIDER_ID)) return ReauthMethod.password;
  return null;
}

/// Re-auth refused: the password did not match.
const reauthWrongPasswordMessage =
    'Incorrect password. Please try again.'; // pragma: allowlist secret

/// Re-auth refused: the Google account picked is not this account's.
const reauthWrongAccountMessage =
    "That's a different account. Choose the account you're deleting.";

/// Re-auth refused for a reason that is not a wrong password, e.g. a Google
/// credential Firebase would not accept.
const reauthNotConfirmedMessage = "Couldn't confirm it's you. Try again.";

/// The signed-in account has no sign-in method re-auth supports.
const reauthUnsupportedMessage =
    "We couldn't confirm it's you for this sign-in method. Contact support "
    'to delete your account.';

/// Current Firebase user id, or `null` when signed out.
///
/// Firestore (offline persistence + sync) is scoped by the Firebase uid, which
/// is available as soon as the Firebase user exists — independent of the Django
/// JWT exchange that gates [AuthState.isAuthenticated]. Consumers that persist
/// or read user-scoped data should watch this rather than the full auth state.
final currentUserIdProvider = Provider<String?>(
  (ref) => ref.watch(authServiceProvider).firebaseUser?.uid,
);

/// Work that must finish while the user is still signed in, run by every
/// sign-out path before the Firebase sign-out. A provider that depends on
/// the signed-in user (the My Plants outbox) cannot be read from
/// [AuthService] (Riverpod reports a circular dependency), so it registers
/// here instead and removes itself when disposed.
class PreSignOutHooks {
  final Set<Future<void> Function()> _hooks = {};

  void add(Future<void> Function() hook) => _hooks.add(hook);

  void remove(Future<void> Function() hook) => _hooks.remove(hook);

  /// Runs every hook in turn; one that throws does not stop the others.
  Future<void> runAll() async {
    for (final hook in List.of(_hooks)) {
      try {
        await hook();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[AUTH] Pre-sign-out hook failed: ${e.runtimeType}');
        }
      }
    }
  }
}

final preSignOutHooksProvider = Provider<PreSignOutHooks>(
  (ref) => PreSignOutHooks(),
);

/// Authentication service that handles Firebase Auth + Django JWT
///
/// This service manages the complete authentication flow:
/// 1. User signs in/up with Firebase (email/password, Google, Apple)
/// 2. Get Firebase ID token
/// 3. Exchange with Django backend → receive JWT
/// 4. Store JWT in secure storage
/// 5. Inject JWT into ApiService for all requests
///
/// Usage:
/// ```dart
/// final authService = ref.read(authServiceProvider.notifier);
///
/// // Sign in
/// await authService.signInWithEmailPassword('email@example.com', 'password');
///
/// // Check auth state
/// final authState = ref.watch(authServiceProvider);
/// if (authState.isAuthenticated) {
///   // User is logged in
/// }
/// ```
@riverpod
class AuthService extends _$AuthService {
  // Harness: test/services/auth_service_test.dart (todo 288, closed 2026-07-31)
  // pins this notifier's three push-registration wiring points —
  // syncAfterLogin() after a successful JWT exchange, clearOnLogout() in
  // signOut(), detach() on a signed-out auth state — plus their ORDER
  // (clearOnLogout must precede the Firebase sign-out that invalidates the
  // JWT it needs), the _authGeneration epoch guard, and the session-expiry
  // exemption for signOut()'s own FCM-clear PATCH (ApiService
  // .skipSessionExpiryKey, see _handleSessionExpired). Every one of those was
  // verified to fail the suite when removed, so treat a red test here as a
  // real regression, not harness noise.
  //
  // Protected getter allows test subclasses to inject a mock FirebaseAuth
  // without triggering Firebase.initializeApp() at construction time.
  @visibleForTesting
  FirebaseAuth get firebaseAuth => FirebaseAuth.instance;
  FirebaseAuth get _firebaseAuth => firebaseAuth;
  final FlutterSecureStorage _secureStorage = authTokenStorage;

  /// Where the Django access token and the sign-up consent marker live
  /// (todo 715, audit M14). iOS: after first unlock, so a token refresh
  /// in the background can write it, and `ThisDeviceOnly`, so an encrypted
  /// backup or a new phone never receives it. An item an older build wrote
  /// under the default (`unlocked`) level is still found: the plugin reads
  /// and deletes across levels, and the next write replaces it under this
  /// one, which every launch's exchange does. Android: the manifest turns
  /// cloud backup off (`android:allowBackup="false"`). On Android 12+ that
  /// does not stop a device-to-device transfer; a store copied that way
  /// cannot be opened with the new device's key, and the plugin resets it,
  /// so the next launch's exchange simply writes it again.
  ///
  /// None of this keeps the user signed in: Firebase holds that session in
  /// its own store, and the access token is minted again on every launch.
  @visibleForTesting
  static const FlutterSecureStorage authTokenStorage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  static const String _jwtKey = 'django_jwt_token';

  /// The key older builds kept the Django refresh token under. Nothing reads
  /// it: an expired access token is replaced by a new exchange of the
  /// Firebase token (todo 462), so the refresh token is no longer stored
  /// (todo 715). Deleted once per launch and on every clear, so an old
  /// install's copy goes.
  static const String _refreshTokenKey = 'django_refresh_token';

  /// The Firebase uid whose owner ticked the sign-up consent box on this
  /// device. The exchange sends `accepted_terms: true` only for that uid, so
  /// an email sign-up verified days later still carries its consent. Deleted
  /// after a successful exchange and by [declineTerms]; never by [_clearJWT].
  static const String _acceptedTermsKey = 'accepted_terms_uid';

  /// Covers a consenting Google sign-in before its uid is known: the
  /// listener's exchange can start before [signInWithGoogle] stores it. Set
  /// for the duration of that call only.
  bool _acceptedTermsPending = false;

  /// [signInWithApple] is running. Any token exchange that starts meanwhile
  /// forces a Firebase token refresh: Apple hands over the user's name only
  /// on the first sign-in, Firebase puts it on the new user record, and a
  /// token minted before that may lack the `name` claim the backend stores
  /// (todo 717).
  bool _appleSignInPending = false;

  /// The uid an Apple sign-in just signed in: its next exchange forces the
  /// refresh too, should the auth-state event arrive after the call returned.
  String? _appleRefreshUid;

  /// The authorization code the last Apple re-auth handed back, for
  /// [revokeAppleSignIn], and whose account it is.
  ({String uid, String code})? _appleRevocation;

  /// The Firebase uid whose exchange the server refused with 428. Only that
  /// user's Firebase account is deleted by [declineTerms]: the signed-in user
  /// may have changed since the sheet opened.
  String? _consentRefusedUid;

  /// Whether that refusal was `policy_update_required`: an existing account,
  /// whose Firebase login [declineTerms] must never delete.
  bool _consentRefusedIsUpdate = false;

  /// [acceptTermsAndRetry] is running: a second tap sends nothing.
  bool _consentRetryInFlight = false;

  // Store StreamSubscription to prevent memory leak
  StreamSubscription<User?>? _authStateSubscription;
  String? _pendingSignedOutMessage;
  int _authGeneration = 0;

  /// The [_authGeneration] signOut() opened. A token refresh in that
  /// generation is serving the sign-out's own FCM clear, so it installs the
  /// token for the clear's re-send and does nothing else: no signed-in state,
  /// no push registration that would undo the clear (todo 500 finding 3,
  /// owner decision 2026-10-10: a generation, not a flag). The next sign-in's
  /// exchange bumps the generation past it, so it needs no reset.
  int _signOutGeneration = -1;

  /// The [_authGeneration] whose login already ran its one-time completion
  /// (push registration, the profile re-fetch). The launch exchange and a
  /// refresh that lands while it runs share a generation, and only the first
  /// of them completes the login (todo 500 finding 3).
  int _loginCompletedGeneration = -1;

  /// A Firebase user has held this device since the last
  /// [_endDeviceSession], so there is a session's device state to clear.
  bool _deviceSessionLive = false;

  /// That user had Google linked, so the Google session is signed out too.
  bool _deviceSessionGoogle = false;

  /// The uid of that user, so a switch straight to another account (no
  /// sign-out between) is told apart from the same user signing in again.
  String? _deviceSessionUid;

  /// The next [_endDeviceSession] may drop the Firestore offline cache: the
  /// signed-in user's queued writes were flushed before Firebase signed out
  /// ([_flushPendingWrites]), or they belong to a deleted account. Otherwise
  /// the cache is kept, because clearing it would delete writes that sync
  /// when that user signs back in (todo 704 review).
  bool _offlineCacheSafeToClear = false;

  /// The [_endDeviceSession] in flight: every sign-out path calls it, and
  /// in production `signOut()` also fires the listener's null branch.
  Future<void>? _deviceSessionEnding;

  @override
  AuthState build() {
    // Initialize with current Firebase user
    final currentUser = _firebaseAuth.currentUser;
    final apiService = ref.read(apiServiceProvider);

    apiService.setSessionExpiredHandler(_handleSessionExpired);
    apiService.setAccessTokenRefresher(_refreshAccessToken);

    // Listen to Firebase auth state changes
    // Store subscription so we can cancel it on disposal
    _authStateSubscription = _firebaseAuth.authStateChanges().listen(
      (user) async {
        if (kDebugMode) {
          debugPrint(
            '[AUTH] Firebase auth state changed: ${redactEmail(user?.email)}',
          );
        }

        if (user != null) {
          final previousUid = _deviceSessionUid;
          _markDeviceSessionLive(user);
          // Firebase went straight from one account to another: no
          // sign-out path ran, so the last account's forum data is
          // forgotten here, before the new one's session starts (audit
          // F130, F24).
          if (previousUid != null && previousUid != user.uid) {
            await _forgetForumData();
          }
          // User signed in → exchange token
          await _exchangeFirebaseTokenForJWT(user);
        } else {
          // User signed out → clear JWT
          // Stop FCM token-rotation re-registration on every signed-out path
          // (covers session expiry and external sign-outs; idempotent after
          // signOut()'s own clearOnLogout). No network call (todo 253 slice 6).
          ref.read(pushRegistrationServiceProvider).detach();
          _authGeneration++;
          // Before the await, so the API session ends with the generation.
          ref.read(apiServiceProvider).setAuthToken(null);
          await _clearJWT();
          final signedOutMessage = _pendingSignedOutMessage;
          _pendingSignedOutMessage = null;
          // An external sign-out (a revoked token, a disabled account) ends
          // the session too, so it forgets whose account this was, in the
          // same frame as the auth flip (todo 558 finding 2).
          _clearAccountProfile();
          state = AuthState(error: signedOutMessage);
          await _endDeviceSession();
        }
      },
      // A platform error on the stream must not become an unhandled zone
      // error (todo 500 finding 11); the next event still arrives.
      onError: (Object error) {
        if (kDebugMode) {
          debugPrint('[AUTH ERROR] Firebase auth state stream error: $error');
        }
      },
    );

    // Cancel subscription when provider is disposed to prevent memory leak
    ref.onDispose(() {
      if (kDebugMode) {
        debugPrint('[AUTH] Cancelling auth state subscription');
      }
      _authStateSubscription?.cancel();
      apiService.setSessionExpiredHandler(null);
      apiService.setAccessTokenRefresher(null);
    });

    // An older build's stored refresh token (todo 715): nothing reads it.
    unawaited(_deleteLegacyRefreshToken());

    // If user is already signed in, exchange token
    if (currentUser != null) {
      _markDeviceSessionLive(currentUser);
      _exchangeFirebaseTokenForJWT(currentUser);
    }

    return AuthState(firebaseUser: currentUser);
  }

  /// Sign in with email and password.
  ///
  /// Returns true when the account's email is not verified yet: the backend
  /// will refuse the token exchange, so the caller shows the "Check your
  /// email" panel instead of leaving the sign-in screen (todo 660).
  ///
  /// When this account was ALREADY the Firebase user (an earlier exchange
  /// failed, typically on the unverified-email 403, and left it signed in to
  /// Firebase), signing in again changes no uid, so `authStateChanges` fires
  /// nothing and the listener never retries. The exchange runs here instead,
  /// with a forced token refresh, so a cached `email_verified=false` token is
  /// not sent again (todo 660).
  ///
  /// Throws [AuthException] if sign in fails
  Future<bool> signInWithEmailPassword(String email, String password) async {
    try {
      state = state.copyWith(isLoading: true, error: null);

      if (kDebugMode) {
        debugPrint('[AUTH] Signing in with email: ${redactEmail(email)}');
      }

      final previousUid = _firebaseAuth.currentUser?.uid;
      final credential = await _firebaseAuth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      final user = credential.user;

      if (kDebugMode) {
        debugPrint(
          '[AUTH] Firebase sign in successful: ${redactEmail(user?.email)}',
        );
      }

      final needsVerification = user != null && !user.emailVerified;
      state = AuthState(
        firebaseUser: user,
        isLoading: false,
        emailVerificationRequired: needsVerification,
      );

      if (user != null && !needsVerification && previousUid == user.uid) {
        // Same uid: no auth-state event is coming, so exchange here.
        await _exchangeFirebaseTokenForJWT(user, forceRefresh: true);
        if (!state.isAuthenticated) {
          if (state.emailVerificationRequired) return true;
          // The root's consent sheet takes it from here.
          if (state.consentRequired) return false;
          // Otherwise the screen would dismiss onto a signed-out Profile
          // with the failure unseen (todo 660 review).
          throw AuthException(
            state.error ?? 'Sign in failed. Please try again.',
          );
        }
      }
      // Otherwise the auth state listener handles the token exchange.
      return needsVerification;
    } on AuthException {
      rethrow;
    } on FirebaseAuthException catch (e) {
      final errorMessage = _handleFirebaseAuthException(e);
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Sign in failed: $e');
      const errorMessage = signInFailedMessage;
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    }
  }

  /// Sign in with Google.
  ///
  /// The backend (`firebase_auth_views.py`) refuses a Firebase token whose
  /// `email_verified` claim is false, whatever the provider (todo 447 item 8),
  /// with 403 "Email address must be verified before logging in.", even for a
  /// uid already bound to an account (todo 449). Firebase marks a Google email
  /// verified, so this path completes at once. An email/password account
  /// completes only after its holder opens the verification mail
  /// [registerWithEmailPassword] sends, then taps "I've verified"
  /// ([confirmEmailVerified]) or signs in again (todo 660).
  ///
  /// It also LINKS rather than duplicating: the exchange falls back to matching
  /// on email and backfills `firebase_uid` onto the existing Django user
  /// (`get_or_create_user_from_firebase`), so an account created by the web
  /// app's Google OAuth button keeps its data.
  ///
  /// No `clientId` is passed to [GoogleSignIn.initialize]: on iOS the plugin
  /// reads `GIDClientID` from `Info.plist`, which is populated from the
  /// committed `GoogleService-Info.plist`. Passing it here as well would
  /// duplicate a value that already has one home.
  ///
  /// [acceptedTerms] is true only from the register screen with the consent
  /// box ticked. It makes the first exchange send `accepted_terms: true`, so
  /// a new Google user gets an account without the consent sheet.
  Future<void> signInWithGoogle({bool acceptedTerms = false}) async {
    if (acceptedTerms) _acceptedTermsPending = true;
    try {
      state = state.copyWith(isLoading: true, error: null);

      // `initialize` must complete exactly once before any other call, and
      // calling it twice is explicitly undefined behaviour in google_sign_in
      // 7.x -- hence the latch rather than an unguarded call per sign-in.
      await _ensureGoogleInitialized();

      final account = await googleSignIn.authenticate();
      final idToken = account.authentication.idToken;

      // google_sign_in 7.x exposes ONLY idToken on GoogleSignInAuthentication
      // (accessToken moved to the authorization client). Firebase accepts an
      // idToken-only credential, but a null one would surface from
      // `signInWithCredential` as an opaque internal error, so name it here.
      if (idToken == null) {
        throw AuthException(
          'Google did not return an ID token. On Android this usually means '
          'the app\'s signing certificate is not registered with Firebase.',
        );
      }

      final credential = GoogleAuthProvider.credential(idToken: idToken);
      final result = await _firebaseAuth.signInWithCredential(credential);
      final signedIn = result.user;
      if (acceptedTerms && signedIn != null) {
        await _secureStorage.write(key: _acceptedTermsKey, value: signedIn.uid);
      }

      if (kDebugMode) {
        debugPrint(
          '[AUTH] Google sign in successful: '
          '${redactEmail(result.user?.email)}',
        );
      }

      // Auth state listener handles the token exchange, as for email/password.
      // It can finish before this line: then its JWT or its consent refusal
      // stands, and only the spinner goes.
      if (state.isAuthenticated || state.consentRequired) {
        state = _notLoading(state);
      } else {
        state = AuthState(firebaseUser: result.user, isLoading: false);
      }
    } on GoogleSignInException catch (e) {
      // A cancel is a normal outcome, not a failure: leaving an error on state
      // would surface a red banner via main.dart's root listener for a user who
      // simply changed their mind.
      if (e.code == GoogleSignInExceptionCode.canceled) {
        state = state.copyWith(isLoading: false, error: null);
        return;
      }
      if (kDebugMode) {
        debugPrint('[AUTH ERROR] Google sign in failed: ${e.code.name}');
      }
      state = state.copyWith(
        isLoading: false,
        error: googleSignInFailedMessage,
      );
      throw AuthException(googleSignInFailedMessage);
    } on FirebaseAuthException catch (e) {
      final errorMessage = _handleFirebaseAuthException(e);
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    } on AuthException {
      state = state.copyWith(isLoading: false);
      rethrow;
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Google sign in failed: $e');
      state = state.copyWith(
        isLoading: false,
        error: googleSignInFailedMessage,
      );
      throw AuthException(googleSignInFailedMessage);
    } finally {
      _acceptedTermsPending = false;
    }
  }

  /// Sign in with Apple, on iOS only ([appleSignInSupported], todo 717).
  ///
  /// firebase_auth runs Apple's native sheet itself
  /// (`signInWithProvider(AppleAuthProvider)`), so no separate plugin is
  /// needed. The `name` scope makes the plugin hand Apple's given and family
  /// name to Firebase with the credential, on the one sign-in Apple sends
  /// them; Firebase sets them as the new user's display name. The exchange
  /// that follows forces a token refresh, so the `name` claim the backend
  /// stores as the account's name is there. The backend still reads the name
  /// only from the verified token, never from the request (audit C8).
  ///
  /// The email may be a `privaterelay.appleid.com` relay address ("Hide My
  /// Email"); Apple marks it verified, so the exchange completes at once, and
  /// it goes through the same `accepted_terms` consent gate as Google.
  /// [acceptedTerms] works exactly as for [signInWithGoogle]. Closing the
  /// sheet is a cancel, not an error: it returns false, and true once
  /// Firebase signed the user in. Throws [AuthException] on a failure.
  Future<bool> signInWithApple({bool acceptedTerms = false}) async {
    if (acceptedTerms) _acceptedTermsPending = true;
    _appleSignInPending = true;
    try {
      state = state.copyWith(isLoading: true, error: null);

      final result = await _firebaseAuth.signInWithProvider(
        appleAuthProvider(),
      );
      final signedIn = result.user;
      if (signedIn != null) {
        // Before any await: an auth-state event still to come must see it.
        _appleRefreshUid = signedIn.uid;
        if (acceptedTerms) {
          await _secureStorage.write(
            key: _acceptedTermsKey,
            value: signedIn.uid,
          );
        }
      }

      if (kDebugMode) {
        debugPrint(
          '[AUTH] Apple sign in successful: ${redactEmail(signedIn?.email)}',
        );
      }

      // The auth state listener handles the token exchange, as for Google.
      if (state.isAuthenticated || state.consentRequired) {
        state = _notLoading(state);
      } else {
        state = AuthState(firebaseUser: signedIn, isLoading: false);
      }
      return signedIn != null;
    } on FirebaseAuthException catch (e) {
      if (e.code == _appleCanceledCode) {
        state = state.copyWith(isLoading: false, error: null);
        return false;
      }
      if (kDebugMode) {
        debugPrint('[AUTH ERROR] Apple sign in failed: ${e.code}');
      }
      final errorMessage = _appleErrorMessage(e);
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Apple sign in failed: $e');
      state = state.copyWith(isLoading: false, error: appleSignInFailedMessage);
      throw AuthException(appleSignInFailedMessage);
    } finally {
      _acceptedTermsPending = false;
      _appleSignInPending = false;
    }
  }

  /// The code firebase_auth's iOS plugin reports when the user closes the
  /// Apple sheet (`ASAuthorizationError.canceled`).
  static const String _appleCanceledCode = 'canceled';

  /// A Firebase code this app maps, or [appleSignInFailedMessage]: the
  /// plugin's own Apple codes (`failed`, `invalid-response`, ...) are not
  /// written for users.
  String _appleErrorMessage(FirebaseAuthException e) {
    if (e.code == 'account-exists-with-different-credential') {
      return appleAccountExistsMessage;
    }
    final mapped = _handleFirebaseAuthException(e);
    return mapped == authFailedMessage ? appleSignInFailedMessage : mapped;
  }

  /// The Apple provider for sign-in and re-auth: the email and the name, the
  /// only data Apple sign-in shares (Guideline 4.8).
  @visibleForTesting
  AuthProvider appleAuthProvider() => AppleAuthProvider()
    ..addScope('email')
    ..addScope('name');

  /// How [freshIdTokenAfterReauth] will re-authenticate the current Firebase
  /// user, or `null` when signed out or no supported method is linked. The
  /// delete screen reads it first, to ask for a password only when one is
  /// needed.
  ReauthMethod? get reauthMethod {
    final user = _firebaseAuth.currentUser;
    if (user == null) return null;
    return reauthMethodFor(user.providerData.map((info) => info.providerId));
  }

  /// Re-authenticate the current Firebase user and return a FORCED fresh ID
  /// token, whose `auth_time` is now: the account-deletion endpoint accepts
  /// only a sign-in younger than 300 s (Plan B task 10).
  ///
  /// Picks the credential with [reauthMethod]: a fresh Apple sign-in when
  /// `apple.com` is linked on iOS, keeping its authorization code for
  /// [revokeAppleSignIn]; else a fresh Google `authenticate()` when
  /// `google.com` is linked ([password] ignored for both); else
  /// `EmailAuthProvider.credential(email, password)`.
  ///
  /// Throws [ReauthCancelledException] when the user backs out (the Google
  /// sheet closed, no password given), and [AuthException] with a readable
  /// message for any other failure. It never touches [state]: the delete
  /// screen shows the error itself, and an error on state would also put up
  /// main.dart's root SnackBar. Re-authenticating keeps the uid, so no
  /// auth-state event fires and no token exchange runs.
  Future<String> freshIdTokenAfterReauth({String? password}) async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw AuthException('Sign in again to delete your account.');
    }
    final method = reauthMethod;
    _appleRevocation = null;
    final Future<void> Function() reauthenticate;
    switch (method) {
      case ReauthMethod.apple:
        reauthenticate = () async {
          final result = await user.reauthenticateWithProvider(
            appleAuthProvider(),
          );
          final code = result.additionalUserInfo?.authorizationCode;
          if (code == null || code.isEmpty) {
            if (kDebugMode) {
              debugPrint('[AUTH] Apple re-auth returned no authorization code');
            }
            return;
          }
          _appleRevocation = (uid: user.uid, code: code);
        };
      case ReauthMethod.google:
        final credential = await _freshGoogleCredential();
        reauthenticate = () => user.reauthenticateWithCredential(credential);
      case ReauthMethod.password:
        final email = user.email;
        if (password == null || password.isEmpty) {
          throw ReauthCancelledException();
        }
        if (email == null) throw AuthException(reauthUnsupportedMessage);
        final credential = EmailAuthProvider.credential(
          email: email,
          password: password,
        );
        reauthenticate = () => user.reauthenticateWithCredential(credential);
      case null:
        throw AuthException(reauthUnsupportedMessage);
    }

    try {
      await reauthenticate();
      final token = await user.getIdToken(true);
      if (token == null) {
        throw AuthException(
          'Could not confirm your sign-in. Please try again.',
        );
      }
      return token;
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) debugPrint('[AUTH] Re-auth refused: ${e.code}');
      if (method == ReauthMethod.apple && e.code == _appleCanceledCode) {
        throw ReauthCancelledException();
      }
      throw AuthException(switch (e.code) {
        'wrong-password' || 'invalid-credential'
            when method == ReauthMethod.password =>
          reauthWrongPasswordMessage,
        'wrong-password' || 'invalid-credential' => reauthNotConfirmedMessage,
        'user-mismatch' => reauthWrongAccountMessage,
        _ when method == ReauthMethod.apple => _appleErrorMessage(e),
        _ => _handleFirebaseAuthException(e),
      });
    }
  }

  /// Revoke the Apple tokens of an account about to be deleted
  /// (Guideline 5.1.1(v), todo 717), with the authorization code
  /// the Apple re-auth in [freshIdTokenAfterReauth] kept. The delete screen
  /// calls it before it sends the deletion request: the call needs the
  /// Firebase user, and the server queues its erase the moment it accepts
  /// the request (todo 717 review).
  ///
  /// Only for that same account, once (the code is single-use). Best-effort
  /// and bounded: the account is already being deleted, so a failure is
  /// logged, never thrown. A no-op for every other sign-in method.
  Future<void> revokeAppleSignIn() async {
    final pending = _appleRevocation;
    _appleRevocation = null;
    if (pending == null) return;
    if (_firebaseAuth.currentUser?.uid != pending.uid) return;
    try {
      await _firebaseAuth
          .revokeTokenWithAuthorizationCode(pending.code)
          .timeout(_deviceStepTimeout);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Apple token revoke failed: $e');
    }
  }

  /// A Google credential from a fresh account pick, reusing the sign-in's
  /// one-time `initialize`.
  Future<AuthCredential> _freshGoogleCredential() async {
    try {
      await _ensureGoogleInitialized();
      final account = await googleSignIn.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null) {
        throw AuthException('Google did not return an ID token.');
      }
      return GoogleAuthProvider.credential(idToken: idToken);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) {
        throw ReauthCancelledException();
      }
      if (kDebugMode) {
        debugPrint('[AUTH ERROR] Google re-auth failed: ${e.code.name}');
      }
      throw AuthException(googleSignInFailedMessage);
    }
  }

  /// Overridable for tests; the plugin exposes only a singleton.
  @visibleForTesting
  GoogleSignIn get googleSignIn => GoogleSignIn.instance;

  Future<void> _ensureGoogleInitialized() async {
    if (_googleInitialized) return;
    await googleSignIn.initialize();
    _googleInitialized = true;
  }

  bool _googleInitialized = false;

  /// Register new user with email and password, and send the verification
  /// mail.
  ///
  /// Returns true when the new account still has to verify its email, which
  /// is always the case for a fresh email/password account: the backend
  /// refuses its token until then (403), so the caller shows the "Check your
  /// email" panel rather than leaving the screen (todo 660). A failed send
  /// does not fail the registration (the account exists); the panel's Resend
  /// tries again.
  ///
  /// Throws [AuthException] if registration fails
  Future<bool> registerWithEmailPassword({
    required String email,
    required String password,
    required String displayName,
  }) async {
    try {
      state = state.copyWith(isLoading: true, error: null);

      if (kDebugMode) {
        debugPrint('[AUTH] Registering new user: ${redactEmail(email)}');
      }

      final credential = await _firebaseAuth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      // The register screen calls this only with the consent box ticked.
      final created = credential.user;
      if (created != null) {
        await _secureStorage.write(key: _acceptedTermsKey, value: created.uid);
      }

      // Update display name
      await credential.user?.updateDisplayName(displayName);
      await credential.user?.reload();

      if (kDebugMode) {
        debugPrint(
          '[AUTH] User registered: ${redactEmail(credential.user?.email)}',
        );
      }

      final user = _firebaseAuth.currentUser ?? credential.user;
      final needsVerification = user != null && !user.emailVerified;
      if (user != null && needsVerification) {
        try {
          await user.sendEmailVerification();
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[AUTH ERROR] Verification email not sent: $e');
          }
        }
      }

      // Auth state listener will handle token exchange (it is refused with
      // the 403 until the email is verified).
      state = AuthState(
        firebaseUser: user,
        isLoading: false,
        emailVerificationRequired: needsVerification,
      );
      return needsVerification;
    } on FirebaseAuthException catch (e) {
      final errorMessage = _handleFirebaseAuthException(e);
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Registration failed: $e');
      const errorMessage = registrationFailedMessage;
      state = state.copyWith(isLoading: false, error: errorMessage);
      throw AuthException(errorMessage);
    }
  }

  /// Send the verification mail again to the current Firebase user.
  ///
  /// Throws [AuthException] when there is no Firebase user or Firebase
  /// refuses (e.g. `too-many-requests`).
  Future<void> resendVerificationEmail() async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw AuthException('Sign in again to resend the verification email.');
    }
    try {
      await user.sendEmailVerification();
    } on FirebaseAuthException catch (e) {
      throw AuthException(_handleFirebaseAuthException(e));
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Resend failed: $e');
      throw AuthException(
        'Could not send the verification email. Please try again.',
      );
    }
  }

  /// "I've verified": reload the Firebase user and, once its email reads as
  /// verified, run the token exchange with a FORCED token refresh, so the
  /// cached `email_verified=false` ID token is not sent again (todo 660).
  ///
  /// Returns true when the exchange signed the user in. When Firebase still
  /// reports the email unverified, sets [emailStillUnverifiedMessage] and
  /// sends nothing to the backend. Throws [AuthException] only when the
  /// reload itself fails.
  Future<bool> confirmEmailVerified() async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw AuthException('Sign in again to finish verifying your email.');
    }
    try {
      await user.reload();
    } on FirebaseAuthException catch (e) {
      throw AuthException(_handleFirebaseAuthException(e));
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Reload failed: $e');
      throw AuthException(
        'Could not check your email status. Please try again.',
      );
    }
    // reload() refreshes the current user; read it again rather than trust
    // the instance held before the call.
    final refreshed = _firebaseAuth.currentUser;
    if (refreshed == null || refreshed.uid != user.uid) return false;
    if (!refreshed.emailVerified) {
      state = AuthState(
        firebaseUser: refreshed,
        error: emailStillUnverifiedMessage,
        emailVerificationRequired: true,
      );
      return false;
    }
    await _exchangeFirebaseTokenForJWT(refreshed, forceRefresh: true);
    return state.isAuthenticated;
  }

  /// "Forgot password?": ask Firebase to mail a password reset link to
  /// [email] (todo 704, audit H7). This resets the Firebase password, the
  /// credential the sign-in form checks; `passwordResetUri` resets the
  /// Django one, for the account-conflict case only.
  ///
  /// A known and an unknown address get the same answer: `user-not-found`
  /// (and `user-disabled`) return normally, as a sent mail does, so the
  /// screen cannot be used to learn which addresses have accounts. Throws
  /// [AuthException] with a fixed message only for what the address does
  /// not decide (a malformed address, a rate limit, no network). Never
  /// touches [state]: the dialog shows its own result, and an error on
  /// state would also put up main.dart's root SnackBar.
  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _firebaseAuth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) debugPrint('[AUTH] Password reset: ${e.code}');
      switch (e.code) {
        case 'user-not-found' || 'user-disabled':
          return;
        case 'invalid-email' || 'too-many-requests' || 'network-request-failed':
          throw AuthException(_handleFirebaseAuthException(e));
        default:
          throw AuthException(passwordResetFailedMessage);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Password reset failed: $e');
      throw AuthException(passwordResetFailedMessage);
    }
  }

  /// Sign out current user
  Future<void> signOut() async {
    try {
      if (kDebugMode) {
        debugPrint('[AUTH] Signing out user');
      }

      // Bump FIRST: an in-flight token exchange must die at its next
      // generation check, or it could complete during the clear below and
      // fire a fresh push registration that undoes it (slice-6 review). The
      // new generation is the sign-out's own: a refresh the clear's 401
      // starts in it only re-sends the clear (todo 500 finding 3).
      _signOutGeneration = ++_authGeneration;
      // Nothing Apple-specific outlives the session (todo 717 review).
      _appleRefreshUid = null;
      _appleRevocation = null;
      // And end the API session now, not at the setAuthToken(null) below: a
      // refresh that finishes during the clear is overtaken by this sign-out
      // and must not report "Your session expired" (todo 498). The token
      // stays set, because the clear still needs it.
      ref.read(apiServiceProvider).endSession();

      // Forget this member's forum data on the phone now, not only at the
      // _endDeviceSession below: the unlock header and session at once, so
      // nothing sent or saved while the sign-out runs brings them back
      // (spec §7.4). Never throws.
      await _forgetForumData();

      // Clear the FCM token server-side BEFORE Firebase sign-out — the PATCH
      // needs the still-valid JWT. Best-effort with an internal timeout; it
      // never throws, so it cannot block or fail sign-out (todo 253 slice 6).
      await ref.read(pushRegistrationServiceProvider).clearOnLogout();

      // While the user is still signed in: the write queue is per user.
      await _flushPendingWrites();
      await _firebaseAuth.signOut();
      await _clearJWT();

      // Clear API service token
      ref.read(apiServiceProvider).setAuthToken(null);

      state = const AuthState();

      // After the state flip, so the signed-in streams are torn down first.
      // Never throws.
      await _endDeviceSession();

      if (kDebugMode) {
        debugPrint('[AUTH] Sign out successful');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Sign out failed: $e');
      // Still signed in, maybe: a later write would go unflushed.
      _offlineCacheSafeToClear = false;
      const errorMessage = signOutFailedMessage;
      state = state.copyWith(error: errorMessage);
      throw AuthException(errorMessage);
    }
  }

  /// Exchange Firebase ID token for Django JWT
  ///
  /// This is called automatically when user signs in.
  ///
  /// [forceRefresh] fetches a new Firebase ID token instead of the cached
  /// one. It is also forced whenever the user's email reads as unverified:
  /// the cached token would carry `email_verified=false` until it expires
  /// (about an hour) even after the link was opened, so a relaunch would get
  /// the same 403 again (todo 660).
  Future<void> _exchangeFirebaseTokenForJWT(
    User user, {
    bool forceRefresh = false,
  }) async {
    final exchangeGeneration = ++_authGeneration;
    final apiService = ref.read(apiServiceProvider);
    // Read before the first await: the Apple sign-in clears it in `finally`.
    final appleRefresh = _appleSignInPending || _appleRefreshUid == user.uid;
    if (_appleRefreshUid == user.uid) _appleRefreshUid = null;

    try {
      if (kDebugMode) {
        debugPrint('[AUTH] Exchanging Firebase token for Django JWT');
      }

      // Prevent a newly signed-in user from inheriting stale bearer tokens if
      // the exchange fails or is superseded by sign-out/user-switch events.
      apiService.setAuthToken(null);
      await _clearJWT();

      // Get Firebase ID token
      final firebaseToken = await user.getIdToken(
        forceRefresh || appleRefresh || !user.emailVerified,
      );

      if (firebaseToken == null) {
        throw AuthException('Failed to get Firebase ID token');
      }

      final body = await _exchangeBody(user, firebaseToken);

      if (!_isCurrentExchange(user, exchangeGeneration)) {
        if (kDebugMode) {
          debugPrint('[AUTH] Ignoring token exchange after user changed');
        }
        return;
      }

      // Call Django backend to exchange token. Send ONLY the Firebase ID token
      // (plus the consent flag) — the backend derives email/display name from
      // the cryptographically verified token, never from client-supplied
      // fields.
      final response = await apiService.post(
        '/auth/firebase-token-exchange/',
        data: body,
        // A 401 here is the Firebase token being refused: refreshing would
        // only repeat this same exchange (todo 462).
        options: Options(extra: {ApiService.skipAuthRefreshKey: true}),
      );

      // The access token only: the refresh token in the response is never
      // stored, since nothing would read it (todo 715).
      final jwtToken = response.data['access_token'] as String?;

      if (jwtToken == null) {
        throw AuthException('No JWT token in response');
      }

      if (!_isCurrentExchange(user, exchangeGeneration)) {
        if (kDebugMode) {
          debugPrint(
            '[AUTH] Ignoring token exchange for signed-out or changed user',
          );
        }
        return;
      }

      // Store the token securely
      await _secureStorage.write(key: _jwtKey, value: jwtToken);

      if (!_isCurrentExchange(user, exchangeGeneration)) {
        if (kDebugMode) {
          debugPrint('[AUTH] Clearing tokens from superseded token exchange');
        }
        await _clearJWTIfMatches(jwtToken);
        return;
      }

      // Update ApiService with new token. The setAuthToken(null) above
      // opened this user's session; the JWT completes it rather than starting
      // another, so a request sent in between still re-sends with it (todo
      // 498).
      apiService.replaceAuthToken(jwtToken);

      // Update state
      state = state.copyWith(firebaseUser: user, jwtToken: jwtToken);

      _completeLogin(exchangeGeneration);

      if (kDebugMode) {
        debugPrint('[AUTH] JWT token exchange successful');
      }
      // The account exists now; the consent has done its job.
      await _forgetAcceptedTerms();
    } on ApiException catch (e) {
      if (!_isCurrentExchange(user, exchangeGeneration)) {
        if (kDebugMode) {
          debugPrint(
            '[AUTH ERROR] Ignoring stale token exchange failure: ${e.message}',
          );
        }
        return;
      }

      if (kDebugMode) {
        debugPrint('[AUTH ERROR] Token exchange failed: ${e.message}');
      }

      // Re-checked after every await: once overtaken, a newer exchange may
      // already hold its own tokens, bearer and state (todo 607 item 2).
      if (!await _clearJWTWhileCurrent(user, exchangeGeneration)) return;
      apiService.setAuthToken(null);

      // Don't throw - allow user to stay signed in to Firebase. For the
      // unverified-email 403 that is what lets "I've verified" and a second
      // sign-in retry the exchange (todo 660).
      final unverified = e.statusCode == 409 && e.code == 'unverified_account';
      // An address blocked from sign-up (ruling R3): the server's own
      // message says so, and verifying the email would not help.
      final blocked =
          e.statusCode == 403 && e.code == 'signup_blocked' && !e.unstructured;
      // Any other view's own JSON 403 means an unverified email; a proxy's
      // HTML 403 says nothing about this account (todo 500 finding 8).
      final emailUnverified =
          e.statusCode == 403 && !e.unstructured && !blocked;
      // A new account without consent: the root's sheet asks for it, so no
      // error SnackBar goes under it.
      // An existing account asked to accept a changed policy opens the same
      // sheet, worded as an update.
      final policyUpdate = _isPolicyUpdateRefusal(e);
      final consent = _isConsentRefusal(e) || policyUpdate;
      if (consent) {
        _consentRefusedUid = user.uid;
        _consentRefusedIsUpdate = policyUpdate;
      }
      state = AuthState(
        firebaseUser: _firebaseAuth.currentUser,
        error: consent
            ? null
            : blocked
            ? e.message
            : emailUnverified
            ? emailNotVerifiedMessage
            : unverified
            ? accountConflictMessage
            : e.statusCode == 409
            ? accountLinkFailedMessage
            : 'Failed to connect to server. Some features may be unavailable.',
        unverifiedAccountConflict: unverified,
        emailVerificationRequired: emailUnverified,
        consentRequired: consent,
        policyUpdate: policyUpdate,
      );
    } catch (e) {
      if (!_isCurrentExchange(user, exchangeGeneration)) {
        if (kDebugMode) {
          debugPrint('[AUTH ERROR] Ignoring stale token exchange failure: $e');
        }
        return;
      }

      if (kDebugMode) {
        debugPrint('[AUTH ERROR] Token exchange failed: $e');
      }

      if (!await _clearJWTWhileCurrent(user, exchangeGeneration)) return;
      apiService.setAuthToken(null);

      state = AuthState(
        firebaseUser: _firebaseAuth.currentUser,
        error: 'Authentication error. Please try again.',
      );
    }
  }

  /// Once per login: register this device's FCM token with the forum
  /// profile, and fetch this account's profile, not the one a mounted screen
  /// still holds from before the sign-out (todo 520). A refresh that already
  /// completed this generation's login (a 401 while the launch exchange ran)
  /// has done both, and a second sync would PATCH twice (todo 500).
  void _completeLogin(int generation) {
    if (_loginCompletedGeneration == generation) return;
    _loginCompletedGeneration = generation;
    // Fire-and-forget: syncAfterLogin catches everything internally, so a
    // push-registration failure can never break login (todo 253 slice 6).
    unawaited(ref.read(pushRegistrationServiceProvider).syncAfterLogin());
    _refetchAccountProfile();
  }

  bool _isCurrentExchange(User user, int exchangeGeneration) {
    return _authGeneration == exchangeGeneration &&
        _firebaseAuth.currentUser?.uid == user.uid;
  }

  Future<void> _clearJWTIfMatches(String accessToken) async {
    final storedAccessToken = await _secureStorage.read(key: _jwtKey);
    if (storedAccessToken == accessToken) {
      await _secureStorage.delete(key: _jwtKey);
    }
  }

  /// [_refreshTokenKey], best effort: storage that fails here fails the
  /// exchange's own write too, and that path reports it.
  Future<void> _deleteLegacyRefreshToken() async {
    try {
      await _secureStorage.delete(key: _refreshTokenKey);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AUTH] Could not delete the legacy refresh token: $e');
      }
    }
  }

  /// Firebase error codes that mean the account itself is gone or its
  /// sign-in revoked: signing in again is the only way on. Every other code
  /// (`network-request-failed`, `too-many-requests`, `internal-error`, ...)
  /// may pass, so it keeps the user signed in (todo 498).
  static const Set<String> _firebaseRefusalCodes = {
    'user-disabled',
    'user-not-found',
    'user-token-expired',
    'invalid-user-token',
  };

  /// Token-exchange statuses that refuse the session outright: an invalid,
  /// expired or unverified Firebase token (401/403), and only when the body
  /// is the view's own JSON (see [_refreshAccessToken]).
  ///
  /// Deliberately not here (todo 500):
  /// * 409, an account that cannot be linked. The launch exchange keeps the
  ///   user signed in to Firebase for it, with the conflict on screen, so a
  ///   refresh does the same rather than replace it with "session expired"
  ///   (owner decision 2026-10-10).
  /// * 400/404/405 and every 5xx/429: a client or deployment bug, or an
  ///   outage. Signing out would not fix any of them, so they stay
  ///   transient, and each 401 tries again.
  static const Set<int> _exchangeRefusalStatuses = {401, 403};

  /// Get a fresh Django access token after a 401, without signing out.
  ///
  /// Re-exchanges the current Firebase ID token, as launch does (owner
  /// decision on todo 462): `getIdToken()` hands back a refreshed Firebase
  /// token when the cached one has expired.
  ///
  /// Returns the new access token, or `null` only when the session is
  /// refused ([_firebaseRefusalCodes], [_exchangeRefusalStatuses]), which
  /// signs the user out. Throws [RefreshSupersededException] when it was
  /// overtaken (no Firebase user any more, a different one, or a newer
  /// generation): `null` there would sign out whoever is current, the new
  /// user B included (todo 500 finding 2). It THROWS anything else for a
  /// failure that may pass (offline, timeout, 5xx, 429, no Firebase token
  /// handed back, a 409 account conflict), which keeps the user signed in:
  /// "Users expect to stay logged in" (owner decision on todo 498).
  ///
  /// Deliberately NOT [_exchangeFirebaseTokenForJWT]: that one bumps
  /// [_authGeneration], clears the stored tokens and the bearer up front (so
  /// requests queued behind the refresh would go out anonymous) and re-runs
  /// push registration, which a token refresh does only when it is what
  /// completes the login (below).
  Future<String?> _refreshAccessToken() async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      // Signed out under the request: the auth-state listener is clearing
      // up, and there is no one left to sign out.
      throw const RefreshSupersededException();
    }
    final generation = _authGeneration;

    final String? firebaseToken;
    try {
      firebaseToken = await user.getIdToken();
    } on FirebaseAuthException catch (e) {
      // Overtaken first, as the exchange's ApiException branch below does: a
      // refusal for A after Firebase switched to B must not sign B out (todo
      // 567 finding 2).
      if (!_isCurrentExchange(user, generation)) {
        throw const RefreshSupersededException();
      }
      if (_firebaseRefusalCodes.contains(e.code)) {
        if (kDebugMode) {
          debugPrint('[AUTH] Access token refresh refused: ${e.code}');
        }
        return null;
      }
      rethrow;
    }
    if (!_isCurrentExchange(user, generation)) {
      throw const RefreshSupersededException();
    }
    if (firebaseToken == null) {
      throw AuthException('Firebase returned no ID token');
    }
    final body = await _exchangeBody(user, firebaseToken);
    if (!_isCurrentExchange(user, generation)) {
      throw const RefreshSupersededException();
    }

    final Response<dynamic> response;
    try {
      response = await ref
          .read(apiServiceProvider)
          .post(
            '/auth/firebase-token-exchange/',
            data: body,
            // The exchange IS the refresh: a 401 on it must neither refresh
            // again nor sign out on its own. The original request's refused
            // recovery signs out, exactly once. And it goes out with no
            // bearer: the view trusts only the Firebase token and runs no
            // authenticator, so the expired one would only ride along.
            options: Options(
              extra: {
                ApiService.skipAuthRefreshKey: true,
                ApiService.skipSessionExpiryKey: true,
                ApiService.omitAuthHeaderKey: true,
              },
            ),
          );
    } on ApiException catch (e) {
      if (!_isCurrentExchange(user, generation)) {
        throw const RefreshSupersededException();
      }
      // A refusal is the view's own JSON answer. A 401/403 page from a proxy
      // or a WAF says nothing about this account (todo 500 finding 8).
      if (_exchangeRefusalStatuses.contains(e.statusCode) && !e.unstructured) {
        if (kDebugMode) {
          debugPrint('[AUTH] Access token refresh refused: ${e.statusCode}');
        }
        return null;
      }
      if (e.statusCode == 409) {
        await _surfaceAccountConflict(user, generation, e);
      }
      final policyUpdate = _isPolicyUpdateRefusal(e);
      if (_isConsentRefusal(e) || policyUpdate) {
        // As for a 409: stay signed in to Firebase, and let the root's
        // consent sheet ask. Transient for the request that asked.
        if (await _clearJWTWhileCurrent(user, generation)) {
          _consentRefusedUid = user.uid;
          _consentRefusedIsUpdate = policyUpdate;
          state = AuthState(
            firebaseUser: user,
            consentRequired: true,
            policyUpdate: policyUpdate,
          );
        }
      }
      rethrow;
    }
    final data = response.data;
    final jwtToken = data is Map ? data['access_token'] : null;
    if (!_isCurrentExchange(user, generation)) {
      throw const RefreshSupersededException();
    }
    if (jwtToken is! String) {
      throw AuthException('The sign-in server sent an unexpected response.');
    }

    await _secureStorage.write(key: _jwtKey, value: jwtToken);
    if (!_isCurrentExchange(user, generation)) {
      await _clearJWTIfMatches(jwtToken);
      throw const RefreshSupersededException();
    }

    // Same user, same session: the requests waiting on this refresh re-send
    // with it (todo 498).
    ref.read(apiServiceProvider).replaceAuthToken(jwtToken);
    if (generation == _signOutGeneration) {
      // signOut()'s FCM clear 401'd and this refresh serves its re-send.
      // Marking the user signed in, or registering push, would undo the
      // sign-out it serves (todo 500 finding 3).
      return jwtToken;
    }
    // The launch exchange failed (or is still running) and this refresh is
    // what signed the user in, so it is also the login that registers push
    // (todo 498) and fetches the account profile again (todo 520), once per
    // generation. A same-session refresh is neither: the profile a screen
    // holds is still this account's.
    final completesLogin = state.jwtToken == null;
    state = state.copyWith(firebaseUser: user, jwtToken: jwtToken);
    unawaited(_forgetAcceptedTerms());
    if (completesLogin) {
      _completeLogin(generation);
    }
    if (kDebugMode) {
      debugPrint('[AUTH] Access token refreshed');
    }
    return jwtToken;
  }

  /// The token-exchange body. `accepted_terms` (the JSON boolean `true`, the
  /// only value the server counts) goes only when this device holds the
  /// current user's consent: a consenting Google sign-in still in flight, or
  /// the stored uid matching. An existing user never needs it, and the server
  /// ignores it for one.
  Future<Map<String, dynamic>> _exchangeBody(User user, String token) async {
    // Read before the await: the Google sign-in clears it in `finally`.
    final pending = _acceptedTermsPending;
    String? storedUid;
    try {
      storedUid = await _secureStorage.read(key: _acceptedTermsKey);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Consent read failed: $e');
    }
    final accepted = pending || _acceptedTermsPending || storedUid == user.uid;
    return {'firebase_token': token, if (accepted) 'accepted_terms': true};
  }

  /// [s] with `isLoading` false and every other field kept ([AuthState.copyWith]
  /// drops the flags and the error).
  static AuthState _notLoading(AuthState s) => AuthState(
    firebaseUser: s.firebaseUser,
    jwtToken: s.jwtToken,
    error: s.error,
    unverifiedAccountConflict: s.unverifiedAccountConflict,
    emailVerificationRequired: s.emailVerificationRequired,
    consentRequired: s.consentRequired,
    policyUpdate: s.policyUpdate,
  );

  static bool _isConsentRefusal(ApiException e) =>
      e.statusCode == 428 && e.code == 'consent_required';

  /// The 428 for an account that exists and has not accepted the current
  /// policy version. Its own code, so [declineTerms] can tell it apart.
  static bool _isPolicyUpdateRefusal(ApiException e) =>
      e.statusCode == 428 && e.code == 'policy_update_required';

  Future<void> _forgetAcceptedTerms() async {
    try {
      await _secureStorage.delete(key: _acceptedTermsKey);
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Consent delete failed: $e');
    }
  }

  /// "Continue" on the consent sheet: record the current user's consent and
  /// run the exchange again, now with `accepted_terms: true`. A call while
  /// one is still running sends nothing.
  Future<void> acceptTermsAndRetry() async {
    if (_consentRetryInFlight) return;
    final user = _firebaseAuth.currentUser;
    if (user == null) return;
    _consentRetryInFlight = true;
    try {
      await _secureStorage.write(key: _acceptedTermsKey, value: user.uid);
      state = AuthState(firebaseUser: user);
      await _exchangeFirebaseTokenForJWT(user);
    } catch (e) {
      // The exchange catches its own failures; this is the storage write.
      if (kDebugMode) debugPrint('[AUTH ERROR] Consent retry failed: $e');
      state = AuthState(
        firebaseUser: _firebaseAuth.currentUser,
        error: 'Something went wrong. Please try again.',
      );
    } finally {
      _consentRetryInFlight = false;
    }
  }

  /// "Cancel" on the consent sheet, or closing it any other way: no account
  /// is created, so the Firebase user made for it goes too. `delete()` can
  /// refuse (`requires-recent-login`, offline); the sign-out still runs.
  /// Never throws.
  Future<void> declineTerms() async {
    // An exchange still in flight must not sign this user in after all.
    _authGeneration++;
    final refusedUid = _consentRefusedUid;
    final existingAccount = _consentRefusedIsUpdate;
    _consentRefusedUid = null;
    _consentRefusedIsUpdate = false;
    // Only the user the 428 was for: never delete some other signed-in one.
    // And never an account that already exists: declining a changed policy
    // signs out and keeps the login.
    final current = _firebaseAuth.currentUser;
    if (!existingAccount &&
        current != null &&
        refusedUid != null &&
        current.uid == refusedUid) {
      await _deleteDeclinedUser(current);
    }
    // Before the sign-out, which the listener's null branch may finish first.
    if (existingAccount) {
      // The account stays, so its queued writes must reach the server or
      // keep the cache, as in signOut().
      await _flushPendingWrites();
    } else {
      // The declined account is deleted (or left to the orphan prune), so
      // its queued writes have nowhere to sync: the cache goes unflushed.
      _offlineCacheSafeToClear = true;
    }
    try {
      await _firebaseAuth.signOut();
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Firebase sign-out failed: $e');
    }
    await _forgetAcceptedTerms();
    try {
      ref.read(apiServiceProvider).setAuthToken(null);
      await _clearJWT();
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH ERROR] Token clear failed: $e');
    }
    state = const AuthState();
    // The push token, the offline cache and the Google session go too.
    await _endDeviceSession();
  }

  /// Waits between the tries of [_deleteDeclinedUser]: one try, then one
  /// more after each delay. Overridable so a test does not sleep.
  @visibleForTesting
  List<Duration> get declineDeleteRetryDelays => const [
    Duration(milliseconds: 500),
    Duration(seconds: 2),
  ];

  /// Delete the Firebase user a declined consent made (todo 704, audit L9),
  /// trying again after each of [declineDeleteRetryDelays] when `delete()`
  /// throws (offline, a timeout). Once the user is signed out this device
  /// can no longer delete it, so what still fails is left to the server's
  /// orphan prune (`apps/users/retention.py`): no Django account owns the
  /// uid. Never throws.
  Future<void> _deleteDeclinedUser(User user) async {
    final delays = declineDeleteRetryDelays;
    for (var attempt = 0; ; attempt++) {
      try {
        await user.delete();
        return;
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            '[AUTH] Consent declined; delete try ${attempt + 1} '
            'failed: $e',
          );
        }
        if (attempt >= delays.length) return;
      }
      await Future<void>.delayed(delays[attempt]);
      // Signed out or switched meanwhile: not ours to delete any more.
      if (_firebaseAuth.currentUser?.uid != user.uid) return;
    }
  }

  /// A 409 on the refresh's exchange: keep the user signed in to Firebase
  /// and put the conflict on screen, as the launch exchange does, instead of
  /// signing out with "session expired" (todo 500 finding 1, owner decision
  /// 2026-10-10). The flag survives, so the sign-in screen still offers the
  /// password reset for `unverified_account`.
  ///
  /// Like the launch 409, the expired JWT goes too: it is deleted from
  /// storage and `jwtToken` is null, so `isAuthenticated` is false (todo 567
  /// finding 5). The bearer stays installed until a sign-out: clearing it
  /// here would end the API session under the refresh, and the request that
  /// asked for it would fail as "overtaken" instead of with the conflict.
  Future<void> _surfaceAccountConflict(
    User user,
    int generation,
    ApiException e,
  ) async {
    if (!await _clearJWTWhileCurrent(user, generation)) return;
    final unverified = e.code == 'unverified_account';
    state = AuthState(
      firebaseUser: user,
      error: unverified ? accountConflictMessage : accountLinkFailedMessage,
      unverifiedAccountConflict: unverified,
    );
  }

  /// Clear authentication state after an unrecoverable API 401 response.
  /// (signOut()'s own FCM-clear PATCH is exempt request-side via
  /// ApiService.skipSessionExpiryKey — a flag here couldn't cover a 401
  /// arriving after the clear's timeout abandoned the request.)
  Future<void> _handleSessionExpired() async {
    if (kDebugMode) {
      debugPrint('[AUTH] Session expired; signing out user');
    }

    const message = 'Your session expired. Please sign in again.';
    _pendingSignedOutMessage = message;
    _authGeneration++;
    // Before any await: clearing the token ends the API session, so a 401
    // that lands meanwhile sees the session over and does not start a second
    // sign-out (todo 498).
    ref.read(apiServiceProvider).setAuthToken(null);
    await _clearJWT();
    // Firebase is still signed in (only the API session expired), so the
    // queued writes can still be flushed before it signs out.
    await _flushPendingWrites();
    await _firebaseAuth.signOut();

    // After the awaits, in the same frame as the auth flip: clearing it
    // first left signed-in screens identity-less for those frames ("No
    // profile data available", every group message read as theirs) (todo
    // 558 finding 3). The Firebase listener's null branch clears it too.
    _clearAccountProfile();
    state = const AuthState(error: message);
    // No JWT is left to unregister push with: the token is deleted on the
    // device instead (todo 704, audit M13).
    await _endDeviceSession();
  }

  /// Records that [user] now holds this device, so the next sign-out clears
  /// what the session left on it ([_endDeviceSession]).
  void _markDeviceSessionLive(User user) {
    _deviceSessionLive = true;
    _deviceSessionUid = user.uid;
    // A flush only covers the session it ran in.
    _offlineCacheSafeToClear = false;
    try {
      if (user.providerData.any(
        (info) => info.providerId == GoogleAuthProvider.PROVIDER_ID,
      )) {
        _deviceSessionGoogle = true;
      }
    } catch (_) {
      // No provider list to read: only a Google sign-in this process
      // ([_googleInitialized]) signs out of Google.
    }
  }

  /// The one routine every sign-out path ends with (todo 704, audit M13):
  /// `signOut()`, a session expiry, a sign-out Firebase reports (a revoked
  /// token, a disabled account) and a declined consent. It
  ///
  /// * deletes this device's FCM token
  ///   ([PushRegistrationService.revokeDeviceToken]), the unregister that
  ///   needs no JWT: FCM refuses sends to it and the backend prunes the row
  ///   at the next one. `signOut()` has already unregistered it with the
  ///   server ([PushRegistrationService.clearOnLogout]) before this;
  /// * clears the Firestore offline cache, the signed-out account's
  ///   `users/<uid>/...` documents (unencrypted, unlimited), but only when
  ///   [_offlineCacheSafeToClear]: its queued writes were flushed first, or
  ///   the account is deleted. Otherwise the cache stays, so those writes
  ///   still sync at the next sign-in (todo 704 review);
  /// * forgets the forum's unlock tokens and offline sync mirror
  ///   ([_forgetForumData], audit F130, F24), first, so a fast sign-in as
  ///   someone else is not wiped late;
  /// * signs out of Google, so the next "Continue with Google" asks for an
  ///   account rather than reusing this one.
  ///
  /// Runs once per session (a second caller awaits the first), never
  /// throws, and is bounded: each step has its own timeout. Collaborators
  /// are read from `ref` before the first await, so it finishes even after
  /// the notifier is disposed.
  Future<void> _endDeviceSession() {
    // Consumed by whichever caller comes first, before the early return.
    final clearCache = _offlineCacheSafeToClear;
    _offlineCacheSafeToClear = false;
    if (!_deviceSessionLive) return _deviceSessionEnding ?? Future.value();
    _deviceSessionLive = false;
    _deviceSessionUid = null;
    // Started now: its synchronous part ends the unlock session before any
    // await, and it reads its stores from `ref` while the notifier is live.
    final forgetForum = _forgetForumData();
    final google = _deviceSessionGoogle || _googleInitialized;
    _deviceSessionGoogle = false;
    final push = ref.read(pushRegistrationServiceProvider);
    final clearOfflineCache = ref.read(firestoreOfflineCacheClearerProvider);
    GoogleSignIn? googleClient;
    try {
      if (google) googleClient = googleSignIn;
    } catch (_) {
      // No plugin behind it (a test): nothing to sign out of.
    }
    final googleToSignOut = googleClient;
    return _deviceSessionEnding = () async {
      await forgetForum;
      await push.revokeDeviceToken();
      if (!clearCache) {
        // Queued writes may still be in it (offline, or a sign-out Firebase
        // reported, which cannot flush): they sync when this user signs back
        // in, so the cache stays (todo 704 review).
        if (kDebugMode) {
          debugPrint('[AUTH] Offline cache kept: writes not confirmed flushed');
        }
      } else {
        try {
          await clearOfflineCache().timeout(_deviceStepTimeout);
        } catch (e) {
          if (kDebugMode) debugPrint('[AUTH] Offline cache clear failed: $e');
        }
      }
      if (googleToSignOut != null) {
        try {
          // google_sign_in 7.x: no call before `initialize`. A session
          // restored at launch was never initialised in this process.
          if (!_googleInitialized) {
            await googleToSignOut.initialize().timeout(_deviceStepTimeout);
            _googleInitialized = true;
          }
          await googleToSignOut.signOut().timeout(_deviceStepTimeout);
        } catch (e) {
          if (kDebugMode) debugPrint('[AUTH] Google sign-out failed: $e');
        }
      }
    }();
  }

  static const Duration _deviceStepTimeout = Duration(seconds: 5);

  /// Forget what the forum keeps on this phone for the member whose session
  /// is ending (audit F130, F24), on every sign-out path ([_endDeviceSession]
  /// and `signOut()`'s early call) and on an account switch:
  ///
  /// * the unlock tokens: the header and the unlock session synchronously,
  ///   so nothing still running sends or saves them, then the store. Through
  ///   [ApiService], not the unlocks provider, which depends on this one;
  ///   its next build sends nothing until a member signs in. The server
  ///   still accepts a forgotten token until it expires or the forum's
  ///   password changes;
  /// * the offline sync mirror (topic titles and the cursor), whose
  ///   generation bump also drops a sync still running for that member.
  ///
  /// Safe to run twice. Never throws.
  Future<void> _forgetForumData() {
    ref.read(apiServiceProvider).endForumUnlockSession();
    final unlocks = ref.read(forumUnlockStoreProvider);
    final mirror = ref.read(forumSyncStoreProvider);
    return Future.wait([unlocks.clear(), mirror.clear()]).then<void>(
      (_) {},
      onError: (Object e) {
        if (kDebugMode) debugPrint('[AUTH] Forum data clear failed: $e');
      },
    );
  }

  /// How long a sign-out waits for Firestore to acknowledge the queued
  /// writes. Overridable so a test does not sleep.
  @visibleForTesting
  Duration get pendingWritesFlushTimeout => _deviceStepTimeout;

  /// Waits for the signed-in user's queued Firestore writes to reach the
  /// backend, so the sign-out after it may clear the offline cache without
  /// losing them (todo 704 review). Must run before `_firebaseAuth.signOut()`:
  /// the queue is per user, and a wait after the sign-out sees none.
  /// A timeout or an error (offline, Firebase not initialised) leaves the
  /// cache in place. Never throws.
  Future<void> _flushPendingWrites() async {
    _offlineCacheSafeToClear = false;
    // My Plants changes still in their undo window go into this user's
    // write queue first, so the wait below covers them too.
    await _runPreSignOutHooks();
    try {
      final flush = ref.read(firestorePendingWritesFlusherProvider);
      await flush().timeout(pendingWritesFlushTimeout);
      _offlineCacheSafeToClear = true;
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH] Pending writes not flushed: $e');
    }
  }

  /// Runs [PreSignOutHooks] (the My Plants outbox writing actions still in
  /// their undo window) while the Firestore write queue is still this
  /// user's. Never throws.
  Future<void> _runPreSignOutHooks() async {
    try {
      await ref.read(preSignOutHooksProvider).runAll();
    } catch (e) {
      if (kDebugMode) debugPrint('[AUTH] Pre-sign-out hook: ${e.runtimeType}');
    }
  }

  /// Forget whose account this was, on every sign-out path but the
  /// profile-screen logout, which clears it itself: session expiry
  /// ([_handleSessionExpired]) and a sign-out Firebase reports (the
  /// listener's null branch, which also covers a revoked token or a disabled
  /// account) (todos 520, 558).
  ///
  /// A forum screen that is still mounted reads the account profile's
  /// `.value`, which keeps the last profile through a reload and a failed
  /// refresh by design (todo 507), so without this the previous user's
  /// username would attribute messages until that screen unmounted.
  /// `clear()`, not `invalidate()`: a rebuild keeps the old profile in
  /// `.value` while it re-fetches. Guarded, because reading an unwatched
  /// autoDispose provider would build it. A dirty one (an invalidate
  /// deferred under a paused watcher) is flushed by the `.notifier` read,
  /// and its build() returns null without a request now that the bearer is
  /// gone (todo 558 finding 1). The next completed sign-in fetches it again
  /// ([_refetchAccountProfile]).
  void _clearAccountProfile() {
    if (ref.read(userProfileServiceProvider.exists)) {
      ref.read(userProfileServiceProvider.notifier).clear();
    }
  }

  /// Fetch the account profile again for the account that just signed in,
  /// when a screen still holds the provider.
  ///
  /// A session-expiry sign-out leaves it at `AsyncData(null)`
  /// ([_handleSessionExpired]), and nothing else fetched it again. The
  /// provider is autoDispose, but a watcher on an OFFSTAGE tab keeps it
  /// alive: go_router wraps an inactive `StatefulShellRoute.indexedStack`
  /// branch in `TickerMode(enabled: false)`, flutter_riverpod pauses a
  /// widget's subscriptions under it, and Riverpod never disposes a provider
  /// that still has (paused) listeners. An expiry on a route that is not
  /// protected never redirects either, so the sign-in screen is PUSHED over
  /// the still-mounted shell — and after a re-login ProfileScreen read that
  /// null as "No profile data available", a data state with no Retry, until
  /// the process restarted (todo 520 review).
  ///
  /// Invalidate, not `clear()`: the rebuild fetches under the bearer just
  /// installed. Every sign-out path that ends a session cleared the last
  /// account's profile ([_clearAccountProfile], or the profile-screen
  /// logout), so the rebuild starts from no profile. Riverpod rebuilds an
  /// invalidated provider only when something actively listens, so with
  /// every watcher paused the rebuild waits for the next read —
  /// ProfileScreen's fresh watch, or the tab coming back on-screen. No
  /// `ref.exists` guard: invalidating a provider nothing holds is a no-op (it
  /// is not built), and a screen's first watch builds it under the new
  /// bearer when it is wanted.
  ///
  /// As a reload, not a refresh (todo 558 finding 4): a refresh over the
  /// cleared AsyncData(null) stays a data value, so ProfileScreen's `when()`
  /// showed "No profile data available" for the whole GET instead of its
  /// spinner, and Riverpod's retry counter was not reset.
  void _refetchAccountProfile() {
    ref.invalidate(userProfileServiceProvider, asReload: true);
  }

  /// Delete the stored tokens, each only while this exchange is still
  /// current: once it is overtaken, a newer exchange may already have stored
  /// its own tokens, and deleting them would sign that user out (todos 587
  /// item 2, 607 item 2). True when the exchange is still current after the
  /// last delete, so the caller may go on to clear the bearer and set state.
  Future<bool> _clearJWTWhileCurrent(User user, int generation) async {
    for (final key in const [_jwtKey, _refreshTokenKey]) {
      if (!_isCurrentExchange(user, generation)) return false;
      await _secureStorage.delete(key: key);
    }
    return _isCurrentExchange(user, generation);
  }

  /// Clear stored JWT tokens
  Future<void> _clearJWT() async {
    await _secureStorage.delete(key: _jwtKey);
    await _secureStorage.delete(key: _refreshTokenKey);
  }

  /// Convert Firebase Auth exception to user-friendly message
  String _handleFirebaseAuthException(FirebaseAuthException e) {
    switch (e.code) {
      case 'user-not-found':
        return 'No account found with this email. Please sign up.';
      case 'wrong-password':
        return 'Incorrect password. Please try again.';
      case 'invalid-credential':
        // Email-enumeration protection: Firebase answers a wrong password
        // and an unknown (or deleted) account alike with this code.
        return 'Incorrect email or password. Please try again.';
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'user-disabled':
        return 'This account has been disabled. Please contact support.';
      case 'email-already-in-use':
        return 'An account already exists with this email.';
      // 'password-does-not-meet-requirements' is what the console policy
      // (Require enforcement) answers; 'weak-password' is Firebase's own
      // six-character floor. Both mean the same rule to the user.
      case 'weak-password':
      case 'password-does-not-meet-requirements':
        return 'Password is too weak. Use at least $minPasswordLength '
            'characters.';
      case 'operation-not-allowed':
        // Reached by BOTH paths now. Naming only email/password sent someone
        // hunting the wrong console toggle when Google is the one disabled.
        return 'That sign-in method is not enabled for this app.';
      case 'too-many-requests':
        return 'Too many failed attempts. Please try again later.';
      case 'network-request-failed':
        return 'Network error. Please check your internet connection.';
      default:
        if (kDebugMode) {
          debugPrint('[AUTH ERROR] Unmapped Firebase code: ${e.code}');
        }
        return authFailedMessage;
    }
  }
}

/// Custom exception for authentication errors
class AuthException implements Exception {
  final String message;

  AuthException(this.message);

  @override
  String toString() => 'AuthException: $message';
}

/// The user backed out of [AuthService.freshIdTokenAfterReauth]: closed the
/// Google sheet or gave no password. Not an error to show.
class ReauthCancelledException extends AuthException {
  ReauthCancelledException() : super('Cancelled.');
}
