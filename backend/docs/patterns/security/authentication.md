# Authentication & Authorization Patterns

**Last Updated**: November 13, 2025
**Consolidated From**:

- `docs/development/AUTHENTICATION_TESTING_PATTERNS_CODIFICATION.md`
- `docs/development/SECURITY_PATTERNS_CODIFIED.md`
- `docs/testing/DRF_AUTHENTICATION_TESTING_PATTERNS.md`

**Status**: ✅ Production-Tested Patterns

---

## Table of Contents

1. [JWT Authentication](#jwt-authentication)
2. [Session Management](#session-management)
3. [OAuth Integration](#oauth-integration)
4. [Django REST Framework Auth](#django-rest-framework-auth)
5. [Testing Patterns](#testing-patterns)
6. [Security Best Practices](#security-best-practices)

---

## JWT Authentication

### Pattern: Secure JWT Secret Keys

**Anti-Pattern** ❌:

```python
# settings.py - INSECURE
JWT_SECRET_KEY = "jwt-dev-secret-key-change-in-production-2024"
SECRET_KEY = "django-insecure-dev-key-change-in-production-2024"
```

**Problems**:

- Predictable keys allow token forgery
- Development keys left in production
- Complete authentication bypass possible
- User impersonation via forged tokens

**Correct Pattern** ✅:

```python
# settings.py
import os
from django.core.exceptions import ImproperlyConfigured

# JWT Secret Key (separate from Django SECRET_KEY)
JWT_SECRET_KEY = os.environ.get('JWT_SECRET_KEY')
if not JWT_SECRET_KEY:
    raise ImproperlyConfigured('JWT_SECRET_KEY environment variable not set')

# Validate key strength in production
if not DEBUG:
    if len(JWT_SECRET_KEY) < 50:
        raise ImproperlyConfigured('JWT_SECRET_KEY must be at least 50 characters')

    # Block insecure patterns
    insecure_patterns = ['insecure', 'dev', 'test', 'sample', 'change', 'example']
    if any(pattern in JWT_SECRET_KEY.lower() for pattern in insecure_patterns):
        raise ImproperlyConfigured('JWT_SECRET_KEY contains insecure pattern')
```

**Generation**:

```bash
# Generate strong JWT secret
python -c "import secrets; print(secrets.token_urlsafe(64))"
```

**Configuration**:

```python
# backend/.env (NEVER commit)
JWT_SECRET_KEY=your-generated-secret-here-64-chars-minimum

# backend/.env.example (commit this)
JWT_SECRET_KEY=generate-with-python-secrets-token-urlsafe-64
```

---

### Pattern: JWT Token Lifecycle

**Correct Implementation**:

```python
# apps/users/authentication.py
from rest_framework_simplejwt.tokens import RefreshToken
from django.contrib.auth import get_user_model

User = get_user_model()

def generate_tokens_for_user(user):
    """
    Generate JWT access and refresh tokens for authenticated user.

    Returns:
        dict: {
            'access': str (5-15 min lifetime),
            'refresh': str (7-30 day lifetime)
        }
    """
    refresh = RefreshToken.for_user(user)
    return {
        'access': str(refresh.access_token),
        'refresh': str(refresh),
    }

# settings.py - Token Configuration
from datetime import timedelta

SIMPLE_JWT = {
    'ACCESS_TOKEN_LIFETIME': timedelta(minutes=15),  # Short-lived
    'REFRESH_TOKEN_LIFETIME': timedelta(days=7),     # Long-lived
    'ROTATE_REFRESH_TOKENS': True,                   # Issue new refresh on use
    'BLACKLIST_AFTER_ROTATION': True,                # Blacklist old refresh tokens
    'ALGORITHM': 'HS256',
    'SIGNING_KEY': JWT_SECRET_KEY,
    'AUTH_HEADER_TYPES': ('Bearer',),
}
```

**Why This Matters**:

- Short access token lifetime limits exposure window
- Refresh token rotation prevents token replay attacks
- Blacklisting ensures old tokens can't be reused

---

### Pattern: Token Refresh with Blacklisting

**Anti-Pattern** ❌:

```python
# Directly using refresh token without blacklisting
def refresh_token_view(request):
    refresh_token = request.data.get('refresh')
    token = RefreshToken(refresh_token)
    return Response({'access': str(token.access_token)})  # Old refresh still valid!
```

**Correct Pattern** ✅:

```python
# apps/users/views.py
from rest_framework.decorators import api_view
from rest_framework.response import Response
from rest_framework_simplejwt.tokens import RefreshToken
from rest_framework_simplejwt.exceptions import TokenError

@api_view(['POST'])
def token_refresh(request):
    """
    Refresh access token using refresh token.
    Blacklists old refresh token and issues new one.
    """
    refresh_token = request.data.get('refresh')

    if not refresh_token:
        return Response({'error': 'Refresh token required'}, status=400)

    try:
        # Parse and validate refresh token
        token = RefreshToken(refresh_token)

        # Blacklist the old refresh token
        token.blacklist()

        # Generate new tokens
        new_refresh = RefreshToken.for_user(token.user)

        return Response({
            'access': str(new_refresh.access_token),
            'refresh': str(new_refresh)
        })

    except TokenError as e:
        return Response({'error': str(e)}, status=401)
```

---

### Pattern: A Logout Always Ends the Session (2026-12-24)

Access tokens live 15 minutes and refreshes are limited per address, so a
logout often comes with an expired access token and no refresh to spend.

- **`logout` needs no access token.** The refresh token (cookie or body) is the
  credential: `@authentication_classes([])` and `AllowAny`. `AllowAny` alone is
  not enough, because simplejwt's `JWTAuthentication` answers an expired
  `Authorization` header with 401 before the view runs. `@csrf_protect` stays:
  with no authenticator, nothing else checks CSRF.
- **It ends the presented session only.** Never blacklist by user id, and never
  run reuse detection there. A spent or unreadable token, or none, gets the
  same 200.
- **`token_refresh` counts only requests that carry a token.** The rate is a
  callable that returns `None` without one, which `django-ratelimit` takes as
  "not limited". A tab whose session was ended elsewhere has no token to send.
  It must get the 400 that says so; a 429 says nothing about the session, and
  the web client keeps the member signed in on it.
- A Django session (`/cms/`, `/admin/`) is not ended here, as before.
- Tests: `apps/users/tests/test_logout_ends_session.py`.

---

## Session Management

### Pattern: Secure Session Configuration

**Correct Configuration**:

```python
# settings.py

# Session cookie security
SESSION_COOKIE_SECURE = not DEBUG  # HTTPS only in production
SESSION_COOKIE_HTTPONLY = True     # Prevent JavaScript access (XSS protection)
SESSION_COOKIE_SAMESITE = 'Lax'    # CSRF protection
SESSION_COOKIE_AGE = 60 * 60 * 24 * 7  # 7 days

# CSRF cookie security
CSRF_COOKIE_SECURE = not DEBUG
CSRF_COOKIE_HTTPONLY = True
CSRF_COOKIE_SAMESITE = 'Lax'

# Session backend (use cache for performance)
SESSION_ENGINE = 'django.contrib.sessions.backends.cache'
SESSION_CACHE_ALIAS = 'default'
```

**Why Each Setting Matters**:

- `SECURE`: HTTPS-only prevents token interception
- `HTTPONLY`: Prevents XSS attacks from stealing tokens
- `SAMESITE='Lax'`: CSRF protection while allowing normal navigation —
  **but a split-domain deploy needs `'None'`**; see "Pattern: Cookie
  Attributes in a Split-Domain Deploy" below
- Cache backend: Fast session lookups, automatic cleanup

---

### Pattern: Account Lockout Protection

**Correct Implementation**:

```python
# apps/core/security.py
from django.core.cache import cache
from datetime import datetime, timedelta

LOCKOUT_TIME_WINDOW = 300  # 5 minutes
MAX_ATTEMPTS = 5
LOCKOUT_DURATION = 900      # 15 minutes

def check_account_locked(username):
    """
    Check if account is locked due to failed login attempts.

    Returns:
        tuple: (is_locked: bool, attempts_remaining: int, lockout_expires: datetime|None)
    """
    cache_key = f"lockout_attempts:{username}"
    attempts = cache.get(cache_key, [])

    # Remove attempts outside time window
    current_time = datetime.now()
    attempts = [
        a for a in attempts
        if (current_time - a['timestamp']).total_seconds() < LOCKOUT_TIME_WINDOW
    ]

    # Check if locked
    if len(attempts) >= MAX_ATTEMPTS:
        oldest_attempt = min(attempts, key=lambda x: x['timestamp'])
        lockout_expires = oldest_attempt['timestamp'] + timedelta(seconds=LOCKOUT_DURATION)

        if current_time < lockout_expires:
            return True, 0, lockout_expires

    # Update cache with cleaned attempts
    cache.set(cache_key, attempts, LOCKOUT_TIME_WINDOW)

    return False, MAX_ATTEMPTS - len(attempts), None

def record_failed_attempt(username):
    """Record failed login attempt for account lockout tracking."""
    cache_key = f"lockout_attempts:{username}"

    # Use optimistic locking for thread safety
    max_retries = 3
    for attempt in range(max_retries):
        attempts = cache.get(cache_key, [])

        # Add new attempt
        attempts.append({
            'timestamp': datetime.now(),
            'ip': get_client_ip()  # Track IP for security logs
        })

        # Atomic cache update
        if cache.add(cache_key, attempts, LOCKOUT_TIME_WINDOW):
            return True

        # If add fails, another thread updated - retry
        cache.set(cache_key, attempts, LOCKOUT_TIME_WINDOW)
        return True

    return False
```

**Testing Pattern**:

```python
# apps/users/tests/test_account_lockout.py
from django.test import TestCase
from django.contrib.auth import get_user_model
from rest_framework.test import APIClient

User = get_user_model()

class AccountLockoutTestCase(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.user = User.objects.create_user(
            username='testuser',
            email='test@example.com',
            password='correct_password123'
        )

    def test_account_locks_after_max_attempts(self):
        """Account should lock after MAX_ATTEMPTS failed logins."""
        # Make MAX_ATTEMPTS failed login attempts
        for i in range(5):
            response = self.client.post('/api/v1/auth/login/', {
                'username': 'testuser',
                'password': 'wrong_password'
            })
            self.assertEqual(response.status_code, 401)

        # Next attempt should be locked
        response = self.client.post('/api/v1/auth/login/', {
            'username': 'testuser',
            'password': 'correct_password123'  # Even correct password fails
        })
        self.assertEqual(response.status_code, 429)  # Too Many Requests
        self.assertIn('Account temporarily locked', response.data['error'])
```

---

## OAuth Integration

### Pattern: Secure OAuth Configuration

**Anti-Pattern** ❌:

```python
# settings.py - INSECURE
GOOGLE_OAUTH2_CLIENT_ID = 'your-google-client-id.apps.googleusercontent.com'
GOOGLE_OAUTH2_CLIENT_SECRET = 'your-google-client-secret'  # Hardcoded!
```

**Correct Pattern** ✅:

```python
# settings.py
GOOGLE_OAUTH2_CLIENT_ID = os.environ.get('GOOGLE_OAUTH2_CLIENT_ID')
GOOGLE_OAUTH2_CLIENT_SECRET = os.environ.get('GOOGLE_OAUTH2_CLIENT_SECRET')

# Validate in production
if not DEBUG:
    if not GOOGLE_OAUTH2_CLIENT_ID or not GOOGLE_OAUTH2_CLIENT_SECRET:
        raise ImproperlyConfigured('OAuth credentials not configured')

# Configure django-allauth
SOCIALACCOUNT_PROVIDERS = {
    'google': {
        'SCOPE': ['profile', 'email'],
        'AUTH_PARAMS': {'access_type': 'online'},
        'APP': {
            'client_id': GOOGLE_OAUTH2_CLIENT_ID,
            'secret': GOOGLE_OAUTH2_CLIENT_SECRET,
            'key': ''
        }
    }
}
```

---

### Pattern: Trust only provider-verified emails

**This is the single source of truth for the verified-email invariant. Every
auth path that matches or creates a Django account by a provider-supplied email
MUST enforce it. A path's local mechanism cross-references back to this section.**

**Invariant**: Never match — or create — a Django account from an email a
provider has not explicitly marked **verified**. **Fail closed**: an absent,
missing, or falsy verification signal is treated as *unverified*.

**Why** ❌: `User.email` is not DB-unique, and accounts created through the
custom OAuth flow carry no allauth `EmailAddress` row to trip a uniqueness
check. So an attacker who controls a provider account whose *unverified* email
equals a victim's address can, depending on the path, either auto-link onto the
victim's account or have a **second** account silently created holding the
victim's email — an account-takeover / impersonation vector.

The signal and the fail-closed enforcement live in different shapes per
provider (a dict claim, a list of email objects, allauth `EmailAddress` rows, a
Firebase JWT claim). They are intentionally **not** consolidated into one
helper: this is a shared *policy*, not shared *code*, and a single
provider-switch function would be a worse abstraction than four local guards.
What is single-sourced is this policy.

| Path | Where it lives | Verification signal | Enforcement on failure |
|------|----------------|---------------------|------------------------|
| Google (web) | `oauth_views._handle_google_callback` | `verified_email` (v2 userinfo) or `email_verified` (OIDC); absent → unverified | strip `email` from the profile so `_find_or_create_user` fails closed |
| allauth (web) | `oauth_adapters.pre_social_login` / `_provider_email_verified` | `sociallogin.email_addresses[].verified` (case-folded match) | raise `ImmediateHttpResponse` → `?error=unverified_email`; never auto-link or fall through to auto-signup |
| Firebase (mobile) | `firebase_auth_views` | `email_verified` claim, or `sign_in_provider` in the trusted federated set (Google, Apple) | 403 at token exchange; `ValueError` before binding a UID onto an existing account |

**The other side of the match: the LOCAL account must have proven its email
too (todo 446).** A provider-verified email proves who the *caller* is, not
who owns the existing account it matches. Password registration
(`views.register`) accepts any email nobody holds yet and logs in at once, so
without this, anyone could register a victim's address first and inherit the
victim's first Google or Firebase sign-in (an account pre-hijack). All three
email-matching paths refuse unless `email_verification.is_email_verified(user)`:

| Path | Where it lives | Enforcement on an unverified local account |
|------|----------------|--------------------------------------------|
| Google (web) | `oauth_views._find_or_create_user` | raise `UnverifiedLocalAccount` → `?error=account_unverified` |
| allauth (web) | `oauth_adapters.pre_social_login` | `ImmediateHttpResponse` → `?error=account_unverified` |
| Firebase (mobile) | `get_or_create_user_from_firebase` email fallback | `ValueError` → 409 |

- **Store:** allauth `EmailAddress.verified`. With `ACCOUNT_UNIQUE_EMAIL`,
  allauth adds a DB constraint that a verified address belongs to one account.
- **Every creation path that starts from a provider-verified email writes a
  verified row** (`mark_email_verified`), or its users are refused on their
  next sign-in. Migration `users.0012` backfilled existing accounts
  (`firebase_uid`, a `SocialAccount`, or an unusable password → verified).
- **Password accounts** verify through an emailed link to web `/verify-email`.
  Confirming needs **both halves**: the key from the inbox, and a session
  signed in to the account the key names (a button **POST**). The key alone is
  not enough. If it were, an attacker could register the victim's address, and
  a victim who clicked the link in their own inbox (for example after a refused
  Google sign-in) would verify the attacker's account for them. Found in review,
  before merge.
  - Keys are signed under our own salt, so allauth's session-less
    `/accounts/confirm-email/<key>/` rejects them.
  - `CustomAccountAdapter.send_confirmation_mail` routes allauth's own
    verification mails through ours.
  - GET changes nothing, because mail scanners prefetch links.
- **Known limit:** a collision with an unverified local account is refused,
  not merged, so the address's real owner cannot use Google until that
  account verifies. It fails closed.

**allauth's `/accounts/` views are still mounted (todo 447).** No client
uses them, but they are reachable, and its password reset is today the only
way the owner of a squatted address can take it back. Each one was driven over
HTTP (`apps/users/tests/test_allauth_surface.py`):

| View | What it could do | What stops it |
|------|------------------|---------------|
| `/accounts/signup/` | create accounts that skip `register`'s checks, rate limit and side effects | `CustomAccountAdapter.is_open_for_signup → False` (social signup kept open explicitly, because allauth's social default defers to the account adapter) |
| `/accounts/password/reset/` | the owner resets a squatter's account and verifies it, while the squatter's refresh token keeps refreshing into it (reproduced) | `signals.revoke_refresh_tokens_on_password_change` blacklists every outstanding refresh token on allauth's `password_reset` / `password_changed` / `password_set` |
| `/accounts/email/` | add an address and make it primary → allauth rewrites `User.email`, around todo 404's read-only field | allauth refuses a primary move onto an unverified address once any address is verified, and nothing verifies a secondary address, because our mail confirms only the CURRENT email. An unverified account gets no allauth session (`ACCOUNT_EMAIL_VERIFICATION = "mandatory"`). Do not "fix" secondary-address verification without re-closing this |

- **Creation paths refuse an address verified on another account**
  (`email_verification.is_address_verified`, case-insensitive): the new account
  could never verify it, so its owner would be refused on the next sign-in.
- **Existing accounts are matched case-insensitively through
  `email_verification.get_account_by_email`.** When case variants sit on
  several accounts, the one account that verified the address wins; with none
  or several verified, the sign-in is refused. Refusing on every ambiguity
  would be a lockout lever: registration compared emails case-exactly until
  todo 447, so a stranger could park `Alice@x` beside the real `alice@x`.
  Registration's uniqueness check is now case-insensitive too.
- **The allauth settings the closure depends on are pinned** by
  `AllauthSettingsGuardTest`: no code-based flows, `SALT` ≠ ours, HMAC keys,
  no confirm-on-GET, mandatory verification, no login on reset, no
  `CHANGE_EMAIL`, no `allauth.headless`.

- **Resolve a provider sign-in by its stable account id before its email**
  (todo 447 slice B). Web OAuth reads the `SocialAccount` row for
  `(provider, id)` first (`oauth_views._linked_account`), as allauth does. A
  provider's email can change; matching by email first found a
  different account (or none) for an identity already linked, and refused it
  forever as "linked elsewhere".
- **The first provider link to a password account revokes and notifies**
  (`account_links.on_first_provider_link`). It closes the cooperative-victim
  residual: the squatter keeps the password, so the address is told and every
  outstanding refresh token is blacklisted, BEFORE the path mints its own. Each
  path needs a durable "first" marker, or it fires on every sign-in: a new
  `SocialAccount` row (web OAuth), `sociallogin.connect` (allauth), or the first
  `firebase_uid` bind (Firebase).
- **"Has a password" is `bool(user.password) and user.has_usable_password()`.**
  Django's `is_password_usable("")` is True, and the Firebase path creates
  users with `password=""`. `has_usable_password()` alone called every mobile
  Google user a password account.
- **allauth's link-based password reset does NOT verify the address.**
  `finalize_password_reset` clears login attempts and sends `password_reset`,
  nothing more; only the by-code flow calls `verify_email_indirectly`. So a
  reset is not a recovery path for verification, and the verification-mail
  cap is a 30-day window, not a lifetime: every link expires after 3 days, and
  a lifetime cap would strand a real owner with no working link.
- **No Firebase provider bypasses a false `email_verified` claim.** Firebase
  sets it true for a verified federated email; web Google already required
  `verified_email`. A "trusted provider" exemption fed unverified addresses
  into the verified store.

**GDPR**: when refusing an unverified email, log the decision but **never the
address** — log the provider and a redacted form only. See
`firebase_auth_views.redact_email`.

---

## Django REST Framework Auth

### Pattern: DRF Permission Classes

**Correct Implementation**:

```python
# apps/forum/permissions.py
from rest_framework import permissions

class IsAuthenticatedOrReadOnly(permissions.BasePermission):
    """Allow unauthenticated read, require auth for write."""

    def has_permission(self, request, view):
        if request.method in permissions.SAFE_METHODS:
            return True
        return request.user and request.user.is_authenticated

class IsAuthorOrModerator(permissions.BasePermission):
    """Object-level permission: author or moderator can modify."""

    def has_object_permission(self, request, view, obj):
        # Read permissions for anyone
        if request.method in permissions.SAFE_METHODS:
            return True

        # Write permissions for author or moderators
        return (
            obj.author == request.user or
            request.user.groups.filter(name='Moderators').exists() or
            request.user.is_staff
        )

# Usage in ViewSet
from rest_framework import viewsets

class PostViewSet(viewsets.ModelViewSet):
    permission_classes = [IsAuthenticatedOrReadOnly]

    def get_permissions(self):
        """Dynamic permissions based on action."""
        if self.action in ['update', 'partial_update', 'destroy']:
            return [IsAuthorOrModerator()]
        return [IsAuthenticatedOrReadOnly()]
```

**Critical Pattern**: ViewSet `get_permissions()` must respect `@action` decorators:

```python
def get_permissions(self):
    """CRITICAL: Let custom actions use their own permission_classes."""

    # ✅ CORRECT: Respect @action decorators
    if self.action in ['custom_action', 'another_custom_action']:
        return super().get_permissions()  # Uses @action permissions

    # Standard CRUD permissions
    if self.action in ['update', 'partial_update', 'destroy']:
        return [IsAuthorOrModerator()]

    return [IsAuthenticatedOrReadOnly()]

@action(detail=True, methods=['POST'], permission_classes=[CustomPermission])
def custom_action(self, request, pk=None):
    # CustomPermission is properly enforced
    pass
```

**Why This Matters**: Without `super().get_permissions()`, `@action` decorators are silently ignored, causing security vulnerabilities (Issue #131).

---

## Testing Patterns

### Pattern: CSRF Token Handling in DRF Tests

**Anti-Pattern** ❌:

```python
# DRF APIClient doesn't auto-handle cookies like Django TestClient
def test_protected_endpoint(self):
    response = self.client.post('/api/v1/auth/login/', data)
    # Fails: Missing CSRF token
```

**Correct Pattern** ✅:

```python
# apps/users/tests/test_authentication.py
from rest_framework.test import APITestCase, APIClient

class AuthTestCase(APITestCase):
    def setUp(self):
        self.client = APIClient()

    def get_csrf_token(self):
        """Helper to get CSRF token from API."""
        response = self.client.get('/api/v1/auth/csrf/')
        csrf_cookie = response.cookies.get('csrftoken')
        if csrf_cookie:
            return csrf_cookie.value
        return self.client.cookies.get('csrftoken', None)

    def test_login_with_csrf(self):
        """Login should require CSRF token."""
        # Get CSRF token
        csrf_token = self.get_csrf_token()

        # Make authenticated request
        response = self.client.post(
            '/api/v1/auth/login/',
            {'username': 'test', 'password': 'test123'},
            HTTP_X_CSRFTOKEN=csrf_token
        )
        self.assertEqual(response.status_code, 200)
```

---

### Pattern: API Versioning in Tests

**Anti-Pattern** ❌:

```python
# Tests use unversioned URLs
response = self.client.post('/api/auth/login/', ...)  # 404 in production!
```

**Correct Pattern** ✅:

```python
# Always match production URL patterns
response = self.client.post('/api/v1/auth/login/', ...)  # ✓

# Use constants for consistency
LOGIN_URL = '/api/v1/auth/login/'
LOGOUT_URL = '/api/v1/auth/logout/'
TOKEN_REFRESH_URL = '/api/v1/auth/token/refresh/'

response = self.client.post(LOGIN_URL, credentials)
```

---

### Pattern: Time-Based Test Mocking

**Anti-Pattern** ❌:

```python
# Global time.time() mocking creates recursive MagicMock errors
with patch('time.time', return_value=future_time):
    # Fails with TypeError: 'MagicMock' object is not callable
```

**Correct Pattern** ✅:

```python
import time
from unittest.mock import patch

def test_lockout_expiry(self):
    """Test that account lockout expires after LOCKOUT_DURATION."""
    # Capture time BEFORE mocking
    lock_time = time.time()

    # Trigger lockout
    for _ in range(5):
        self.client.post(LOGIN_URL, wrong_credentials)

    # Mock time at module level where security check happens
    with patch('apps.core.security.time.time') as mock_time:
        mock_time.return_value = lock_time + 901  # After 15min lockout

        # Now login should work
        response = self.client.post(LOGIN_URL, correct_credentials)
        self.assertEqual(response.status_code, 200)
```

---

### Pattern: Layered Security Testing

**Anti-Pattern** ❌:

```python
# Expecting single status code from multiple security layers
def test_rate_limit(self):
    for _ in range(100):
        response = self.client.post(LOGIN_URL, data)

    self.assertEqual(response.status_code, 429)  # Might be 401 from account lockout!
```

**Correct Pattern** ✅:

```python
def test_rate_limit(self):
    """Test rate limiting - may trigger before or after account lockout."""
    for _ in range(100):
        response = self.client.post(LOGIN_URL, wrong_credentials)

    # Accept responses from EITHER rate limiting OR account lockout
    self.assertIn(
        response.status_code,
        [401, 429],  # 401 = lockout, 429 = rate limit
        "Expected either account lockout (401) or rate limit (429)"
    )

    # Conditional assertions based on which layer triggered
    if response.status_code == 429:
        self.assertIn('rate limit', response.data['error'].lower())
        self.assertIn('Retry-After', response)
    else:
        self.assertIn('locked', response.data['error'].lower())
```

---

## Security Best Practices

### Secret Management Checklist

- [ ] All secrets in environment variables (`.env`)
- [ ] `.env` in `.gitignore` (NEVER commit)
- [ ] `.env.example` with placeholder values (commit this)
- [ ] Production secrets validated (length, insecure patterns)
- [ ] Secrets rotated after any exposure
- [ ] Pre-commit hooks to detect secrets

### Authentication Security Checklist

- [ ] JWT secrets separate from Django SECRET_KEY
- [ ] Short access token lifetime (5-15 minutes)
- [ ] Refresh token rotation enabled
- [ ] Token blacklisting on logout/refresh
- [ ] Account lockout after N failed attempts
- [ ] Rate limiting on authentication endpoints
- [ ] HTTPS enforced in production
- [ ] HttpOnly, Secure, SameSite cookies
- [ ] Cookie attributes derived from settings — no hardcoded `samesite=` or
      stale `path=` in app code (see Cookie Attributes pattern)

### Testing Security Checklist

- [ ] CSRF token handling in DRF tests
- [ ] API versioning in test URLs
- [ ] Time-based mocking at module level
- [ ] Layered security conditional assertions
- [ ] Test both success and failure paths
- [ ] Test account lockout expiry
- [ ] Test token expiry and refresh

---

### Pattern: Cookie Attributes in a Split-Domain Deploy (2026-08-13, PR #530)

**Problem**: `set_jwt_cookies()` hardcoded `samesite="Strict"` in production.
The prod deploy is split-domain (Cloudflare frontend → Railway API), and
browsers never send `Strict` cookies cross-site — login returned 200, then
every authenticated call 401'd. The refresh cookie's `path="/api/auth/"` also
pointed at the deprecated mount instead of `/api/v1/auth/`, so token rotation
was equally dead. Every test stayed green: the Django test client ignores
cookie `path`/`samesite`/`secure`/`domain` entirely.

**Rule**: cookie attributes are deployment-topology decisions. They live in
settings (already env-driven per deploy); app code mirrors them — never
re-decides them inline.

```python
# apps/users/authentication.py
REFRESH_COOKIE_PATH = "/api/v1/auth/"  # must match the v1 mount in urls.py

def _jwt_cookie_flags() -> Tuple[Optional[str], bool]:
    samesite = settings.SESSION_COOKIE_SAMESITE  # env sets "None" on split-domain prod
    secure = not settings.DEBUG or str(samesite).lower() == "none"  # browsers require the pair
    return samesite, secure
```

Set **and clear** with the same attributes — a cross-site response may only
set (and therefore expire) `SameSite=None` cookies, and `delete_cookie`
derives its Secure flag from `samesite`.

**Test pattern** — the only way to catch attribute drift, since the test
client won't:

```python
refresh_path = response.cookies["refresh_token"]["path"]
self.assertEqual(refresh_path, REFRESH_COOKIE_PATH)
self.assertTrue(reverse("v1:users:token_refresh").startswith(refresh_path))

@override_settings(SESSION_COOKIE_SAMESITE="None", DEBUG=False)  # the prod shape
def test_cross_site_deploy_gets_samesite_none_and_secure(self): ...
```

See `docs/LEARNINGS.md` 2026-08-13 for the full incident.

## Expiring Unverified Accounts

`manage.py expire_unverified_accounts` (todo 447 slice C) deletes password
accounts that never verified their email and never came back. Deleting a user
is the most destructive thing a job can do here: foreign keys to `User` are
CASCADE in some places (DMs, blog comments, plant IDs) and SET_NULL in others
(forum posts, topics, revisions, refresh tokens). So the rules err towards
keeping the account.

1. **SQL filters for the owner-named rules.** Password, no verified address,
   no provider link, not staff, age, no sign-in after registering, no forum
   post, topic or revision.
2. **"Never signed in" checks three signals.** `last_login` moves on a
   password sign-in only. The refresh view stamps `User.last_token_refresh`
   on every rotation (todo 485), and it rotates through
   `RefreshToken.for_user`, which writes an `OutstandingToken` created after
   `date_joined` plus a small margin. Registration's own token lands a
   fraction of a second after the row. `flushexpiredtokens`, which the same
   cron runs first, deletes token rows once they expire, so the stamp is the
   guard that keeps a refresh-only user who went idle. Never stamp
   `last_login` on refresh: Django's password-reset token hashes it, so every
   refresh would void the reset links already sent.
3. **A backstop against a measured baseline.** Registration hands back a
   15-minute access token, so an account that "never signed in" can still own
   data. Count every relation, hidden ones included, and allow only what a
   real registration leaves behind:

   ```python
   for field in user._meta.get_fields(include_hidden=True):
       if field.auto_created and not field.concrete:          # reverse relations
           model = field.related_model
           if model._meta.auto_created:                        # m2m through table
               continue
           rows = model._base_manager.filter(**{field.field.name: user})
           if rows.count() > SIGNUP_ROWS.get(model._meta.label, 0):
               return model._meta.label                        # keep the account
       elif field.many_to_many or field.one_to_many:           # forward m2m, generic
           ...
   ```

   Measure `SIGNUP_ROWS` by posting to `/api/v1/auth/register/` in a test and
   listing the non-empty relations. Do not write it from memory. A model added
   later is then covered automatically.
4. **List, then re-check under a lock.** Collect candidate ids first. Then, per
   account, in its own `transaction.atomic()`, re-run the candidate query with
   `select_for_update().filter(pk=pk)` and delete. An account that signs in
   mid-run is kept, and a failed delete rolls back only itself.
5. **Delete the account's `OutstandingToken` rows explicitly.** The FK is
   SET_NULL, so they would otherwise stay behind with no user.
6. **Make the overlapping guards testable.** The backstop also catches a forum
   post, so removing the explicit post filter would survive a plain "was it
   kept?" test. The summary line counts "candidates" (SQL) apart from "kept"
   (per-row checks), and each test asserts the whole line, so every guard
   fails its own test under mutation.

`--dry-run` reports without deleting. Production ran it as a dry run until the
counts had been read (0 candidates every night, 2026-10-01 to 2026-10-11); the
nightly `forum-prune-cron` now deletes (todo 485).

---

## Related Patterns

- **CSRF Protection**: See `csrf-protection.md`
- **File Upload Security**: See `file-upload.md`
- **Input Validation**: See `input-validation.md`
- **Secret Management**: See `secret-management.md`
- **Rate Limiting**: See `../api/rate-limiting.md`

---

**Last Reviewed**: November 13, 2025
**Pattern Count**: 16 authentication patterns
**Status**: ✅ Production-validated across 278+ backend tests

## Policy re-consent on every path that issues tokens (todo 701)

An account whose `policy_version_accepted` is not `LEGAL_POLICY_VERSION` gets
no tokens until the request carries the JSON boolean `accepted_terms: true`.
The check is one call, after the identity is proven and the account is known
to be active:

```python
if not confirm_current_policy(user, is_accepted(data.get("accepted_terms"))):
    return policy_updated_response()  # 428, code "policy_update_required"
```

It is in `login`, `token_refresh` (before the old token is blacklisted, so the
same token works once the person accepts), the Firebase exchange and the web
OAuth callback, which parks the profile for `/signup/finish?reason=policy_updated`.
A new path that calls `set_jwt_cookies` or `RefreshToken.for_user` needs it too.

- The code is **not** `consent_required`. App builds 20 and 21 answer that
  code with a sheet whose Cancel deletes the Firebase login: right for an
  account that does not exist yet, destructive for one that does. Those
  builds show a generic connection error for `policy_update_required`.
- Changing `LEGAL_POLICY_VERSION` asks every account again at its next
  sign-in or refresh. Bump it only with a policy text change.
- Tests: `apps/users/tests/test_policy_reconsent.py`.

**Session sign-ins** have no consent box, so they refuse instead of asking:

- The API's session authenticator is `PolicyCheckedSessionAuthentication`
  (`apps/users/authentication.py`). A session of an account that must accept
  is treated as signed out, never raised as an error: an error would also
  refuse the login request that carries `accepted_terms`.
- `/cms/` (`WAGTAILADMIN_USER_LOGIN_FORM`) and `/admin/`
  (`admin.site.login_form`, set in `UsersConfig.ready`) use the forms in
  `apps/users/login_forms.py`, whose `confirm_login_allowed` tells the account
  to sign in on the website once.
- allauth's pages (`/accounts/login/`, the sign-in after a password reset)
  go through `CustomAccountAdapter.pre_login`, which redirects to the
  website's `/login`.
- Tests: `apps/users/tests/test_policy_session_paths.py`.
