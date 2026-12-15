"""allauth's mounted ``/accounts/`` views, driven over HTTP (todo 447).

The web and mobile clients use the custom ``/api/v1/auth/`` endpoints, but
allauth's views stay mounted: its password reset is the only way the owner of a
squatted address can take it back. These tests pin what those views can and
cannot do to the email-verification closure from todo 446.
"""

import re
from unittest.mock import MagicMock
from urllib.parse import urlparse

from allauth.account import app_settings as allauth_settings
from allauth.account.adapter import get_adapter as get_account_adapter
from allauth.account.models import EmailAddress
from allauth.account.signals import password_changed, password_set
from allauth.account.utils import get_login_redirect_url
from allauth.core import context
from allauth.socialaccount.adapter import DefaultSocialAccountAdapter
from allauth.socialaccount.helpers import complete_social_login
from allauth.socialaccount.models import SocialAccount, SocialLogin
from apps.users.constants import LEGAL_POLICY_VERSION
from apps.users.email_verification import (
    VERIFY_SALT,
    is_email_verified,
    mark_email_verified,
)
from apps.users.oauth_adapters import CustomAccountAdapter, CustomSocialAccountAdapter
from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.models import AnonymousUser
from django.contrib.messages.middleware import MessageMiddleware
from django.contrib.sessions.middleware import SessionMiddleware
from django.core import mail
from django.core.cache import cache
from django.test import Client, RequestFactory, TestCase
from rest_framework_simplejwt.token_blacklist.models import OutstandingToken
from rest_framework_simplejwt.tokens import RefreshToken

User = get_user_model()

PASSWORD = "TestPassword123!"  # pragma: allowlist secret
NEW_PASSWORD = "Another-Passw0rd-99"  # pragma: allowlist secret


class AllauthSettingsGuardTest(TestCase):
    """The key-alone-cannot-verify closure holds only while these stay put.
    Each one, changed, opens a way to verify or sign in without both halves
    (the inbox key AND a session for the key's account)."""

    def test_no_code_based_flows(self):
        # A code is a key without our salt or our session check.
        self.assertFalse(allauth_settings.EMAIL_VERIFICATION_BY_CODE_ENABLED)
        self.assertFalse(allauth_settings.LOGIN_BY_CODE_ENABLED)
        self.assertFalse(allauth_settings.PASSWORD_RESET_BY_CODE_ENABLED)

    def test_allauth_keys_cannot_carry_ours(self):
        # Our keys are rejected by /accounts/confirm-email/ only because the
        # salts differ and allauth uses HMAC keys.
        self.assertNotEqual(allauth_settings.SALT, VERIFY_SALT)
        self.assertTrue(allauth_settings.EMAIL_CONFIRMATION_HMAC)
        self.assertFalse(allauth_settings.CONFIRM_EMAIL_ON_GET)

    def test_unverified_accounts_get_no_allauth_session(self):
        # MANDATORY is what stops allauth's login (and a reset) from giving an
        # unverified account a session, which /accounts/email/ would accept.
        self.assertEqual(allauth_settings.EMAIL_VERIFICATION, "mandatory")
        self.assertFalse(allauth_settings.LOGIN_ON_PASSWORD_RESET)
        self.assertFalse(allauth_settings.CHANGE_EMAIL)

    def test_headless_is_not_installed(self):
        # allauth.headless exposes its own verify/login endpoints.
        self.assertNotIn("allauth.headless", settings.INSTALLED_APPS)


class AllauthSignupClosedTest(TestCase):
    def setUp(self):
        cache.clear()

    def test_accounts_signup_creates_nobody(self):
        response = Client().post(
            "/accounts/signup/",
            {
                "email": "side@example.com",
                "username": "sidedoor",
                "password1": NEW_PASSWORD,
                "password2": NEW_PASSWORD,
            },
        )

        self.assertFalse(User.objects.filter(username="sidedoor").exists())
        self.assertNotEqual(response.status_code, 302)

    def test_social_signup_is_closed(self):
        # Accounts are created only by the consent-gated paths (Plan A task 4).
        request = RequestFactory().get("/accounts/google/login/callback/")

        self.assertFalse(
            CustomSocialAccountAdapter().is_open_for_signup(request, MagicMock())
        )


def _social_request():
    request = RequestFactory().get("/accounts/google/login/callback/")
    # process_request never calls get_response, so a stub stands in for it.
    SessionMiddleware(lambda r: None).process_request(request)  # type: ignore[arg-type]
    MessageMiddleware(lambda r: None).process_request(request)  # type: ignore[arg-type]
    request.user = AnonymousUser()
    return request


def _google_sociallogin(request, uid, email):
    account = SocialAccount(provider="google", uid=uid, extra_data={"email": email})
    return SocialLogin(
        account=account,
        user=User(email=email),
        email_addresses=[EmailAddress(email=email, verified=True, primary=True)],
        # A provider-started login carries its provider; allauth's email
        # lookup reads its settings.
        provider=account.get_provider(request),
    )


class AllauthSocialSignupConsentTest(TestCase):
    """Driven through ``complete_social_login``: a new identity creates no
    account, while existing accounts keep signing in."""

    def setUp(self):
        cache.clear()

    def test_new_social_identity_creates_no_user(self):
        request = _social_request()
        before = User.objects.count()

        with context.request_context(request):
            complete_social_login(
                request,
                _google_sociallogin(request, "g-stranger", "stranger@example.com"),
            )

        self.assertEqual(User.objects.count(), before)
        self.assertFalse(User.objects.filter(email="stranger@example.com").exists())
        self.assertFalse(SocialAccount.objects.filter(uid="g-stranger").exists())
        self.assertFalse(request.user.is_authenticated)

    def test_new_identity_for_an_existing_verified_user_connects_and_logs_in(self):
        user = User.objects.create_user(
            "owner",
            "owner@example.com",
            PASSWORD,
            policy_version_accepted=LEGAL_POLICY_VERSION,
        )
        mark_email_verified(user)
        request = _social_request()

        with self.captureOnCommitCallbacks(execute=True):
            with context.request_context(request):
                response = complete_social_login(
                    request,
                    _google_sociallogin(request, "g-owner", "owner@example.com"),
                )

        self.assertEqual(response.status_code, 302)
        self.assertEqual(request.user, user)
        self.assertTrue(SocialAccount.objects.filter(uid="g-owner", user=user).exists())


class SocialLoginRedirectTest(TestCase):
    """The redirect after a social login is the ACCOUNT adapter's (todo 418).

    ``CustomSocialAccountAdapter`` overrode ``get_login_redirect_url`` to send
    allauth to ``/api/auth/oauth/<provider>/callback/``, reading the provider
    from a request attribute nothing set, so the URL was always
    ``.../unknown/callback/``. It never ran: ``complete_social_login`` ends in
    ``perform_login``, whose redirect comes from
    ``allauth.account.utils.get_login_redirect_url``, and that asks the
    account adapter. The override is deleted. The second test drives the real
    chain (todo 553 finding 7), so a social-side redirect hook under any name
    that allauth grows shows up as a different Location."""

    def test_social_login_redirect_is_the_account_adapters(self):
        request = RequestFactory().get("/accounts/google/login/callback/")

        self.assertIsInstance(get_account_adapter(request), CustomAccountAdapter)
        self.assertEqual(get_login_redirect_url(request), "/")
        self.assertFalse(hasattr(DefaultSocialAccountAdapter, "get_login_redirect_url"))
        self.assertNotIn("get_login_redirect_url", vars(CustomSocialAccountAdapter))

    def test_complete_social_login_redirects_to_the_account_adapters_url(self):
        user = User.objects.create_user(
            "social",
            "social@example.com",
            PASSWORD,
            policy_version_accepted=LEGAL_POLICY_VERSION,
        )
        mark_email_verified(user)
        SocialAccount.objects.create(user=user, provider="google", uid="g-social")
        request = RequestFactory().get("/accounts/google/login/callback/")
        # process_request never calls get_response, so a stub stands in for it.
        SessionMiddleware(lambda r: None).process_request(request)  # type: ignore[arg-type]
        MessageMiddleware(lambda r: None).process_request(request)  # type: ignore[arg-type]
        request.user = AnonymousUser()
        account = SocialAccount(
            provider="google",
            uid="g-social",
            extra_data={"email": "social@example.com"},
        )
        # The real callback always sets the provider; allauth 65.23 calls it
        # once the login is processed.
        sociallogin = SocialLogin(
            account=account,
            user=User(email="social@example.com"),
            provider=account.get_provider(request),
        )

        with context.request_context(request):
            response = complete_social_login(request, sociallogin)

        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/")
        # The returning login really signed this user in.
        self.assertEqual(request.user, user)


def _register(test, client, username, email):
    csrf = client.get("/api/v1/auth/csrf/").cookies["csrftoken"].value
    with test.captureOnCommitCallbacks(execute=True):
        response = client.post(
            "/api/v1/auth/register/",
            data={
                "username": username,
                "email": email,
                "password": PASSWORD,
                "confirmPassword": PASSWORD,
                "accepted_terms": True,
            },
            HTTP_X_CSRFTOKEN=csrf,
            content_type="application/json",
        )
    test.assertEqual(response.status_code, 201)
    return response.cookies["refresh_token"].value


def _refresh_status(refresh_token):
    client = Client()
    csrf = client.get("/api/v1/auth/csrf/").cookies["csrftoken"].value
    client.cookies["refresh_token"] = refresh_token
    return client.post("/api/v1/auth/token/refresh/", HTTP_X_CSRFTOKEN=csrf).status_code


class PasswordResetRevokesRefreshTokensTest(TestCase):
    """Finding 13, reproduced before the fix: the squatter's refresh token
    outlived the owner's reset and refreshed into the verified account."""

    def setUp(self):
        cache.clear()

    def test_reset_revokes_the_squatters_refresh_token(self):
        squatter_refresh = _register(self, Client(), "squatter", "owner@example.com")
        mail.outbox.clear()

        owner = Client()
        owner.post("/accounts/password/reset/", {"email": "owner@example.com"})
        link = re.search(
            r"https?://\S+/accounts/password/reset/key/\S+", str(mail.outbox[-1].body)
        )
        assert link is not None, mail.outbox[-1].body
        response = owner.get(urlparse(link.group(0)).path, follow=True)
        owner.post(
            response.redirect_chain[-1][0],
            {"password1": NEW_PASSWORD, "password2": NEW_PASSWORD},
        )

        self.assertTrue(
            User.objects.get(username="squatter").check_password(NEW_PASSWORD)
        )
        self.assertEqual(_refresh_status(squatter_refresh), 401)

    def test_change_and_set_revoke_every_refresh_token(self):
        user = User.objects.create_user("someone", "someone@example.com", PASSWORD)
        for signal in (password_changed, password_set):
            with self.subTest(signal=signal):
                tokens = [str(RefreshToken.for_user(user)) for _ in range(2)]

                signal.send(sender=User, request=None, user=user)

                for token in tokens:
                    self.assertEqual(_refresh_status(token), 401)
        self.assertEqual(
            OutstandingToken.objects.filter(
                user=user, blacklistedtoken__isnull=True
            ).count(),
            0,
        )


class AllauthEmailManagementTest(TestCase):
    """Finding 6: ``/accounts/email/`` could change ``User.email``, around
    todo 404's read-only profile field, by adding an address and making it
    primary. Driven over HTTP, it cannot."""

    def setUp(self):
        cache.clear()

    def test_verified_account_cannot_move_its_email(self):
        user = User.objects.create_user(
            "owner",
            "owner@example.com",
            PASSWORD,
            policy_version_accepted=LEGAL_POLICY_VERSION,
        )
        mark_email_verified(user)
        client = Client()
        client.post("/accounts/login/", {"login": "owner", "password": PASSWORD})
        mail.outbox.clear()

        client.post(
            "/accounts/email/", {"email": "other@example.com", "action_add": ""}
        )
        client.post(
            "/accounts/email/", {"email": "other@example.com", "action_primary": ""}
        )

        user.refresh_from_db()
        self.assertEqual(user.email, "owner@example.com")
        # allauth refuses a primary move onto an unverified address, and nothing
        # can verify a secondary one: our mail only confirms the CURRENT email
        # (finding 14). That is what keeps this closed.
        self.assertFalse(
            EmailAddress.objects.get(user=user, email="other@example.com").verified
        )
        self.assertEqual(len(mail.outbox), 0)
        self.assertTrue(is_email_verified(user))

    def test_unverified_account_gets_no_session_to_manage_email(self):
        _register(self, Client(), "fresh", "fresh@example.com")
        client = Client()

        client.post("/accounts/login/", {"login": "fresh", "password": PASSWORD})
        response = client.get("/accounts/email/")

        self.assertEqual(response.status_code, 302)
        self.assertTrue(response["Location"].startswith("/accounts/login/"))
