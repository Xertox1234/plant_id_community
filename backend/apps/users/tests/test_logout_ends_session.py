"""A logout ends the session it is sent with, whatever else has run out.

The access token may have expired and the refresh limit may be used up: neither
may leave the refresh token good for another tab to renew the session with.
"""

from datetime import timedelta
from typing import Optional

from apps.plant_identification.constants import RATE_LIMITS
from apps.users.authentication import issue_refresh_token
from apps.users.constants import LEGAL_POLICY_VERSION
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase
from freezegun import freeze_time
from rest_framework.test import APIClient
from rest_framework_simplejwt.token_blacklist.models import BlacklistedToken
from rest_framework_simplejwt.tokens import AccessToken, RefreshToken

User = get_user_model()
LOGOUT_URL = "/api/v1/auth/logout/"
REFRESH_URL = "/api/v1/auth/token/refresh/"
LIMIT = int(RATE_LIMITS["auth_endpoints"]["token_refresh"].split("/")[0])


class SessionEndTestCase(TestCase):
    client: APIClient  # DRF test client; TestCase declares Django's Client

    def setUp(self) -> None:
        cache.clear()
        self.user = self._user("grower")
        self.client = self._browser()

    def _user(self, username: str):
        return User.objects.create_user(
            policy_version_accepted=LEGAL_POLICY_VERSION,
            username=username,
            email=f"{username}@example.com",
        )

    def _browser(self) -> APIClient:
        browser = APIClient(enforce_csrf_checks=True)
        self.csrf = browser.get("/api/v1/auth/csrf/").cookies["csrftoken"].value
        browser.credentials(HTTP_X_CSRFTOKEN=self.csrf)
        return browser

    def _expired_access(self) -> str:
        token = AccessToken.for_user(self.user)
        token.set_exp(lifetime=-timedelta(minutes=1))
        return str(token)

    def _refresh(self, token: object):
        browser = self._browser()
        browser.cookies["refresh_token"] = str(token)
        return browser.post(REFRESH_URL)

    def _is_blacklisted(self, token: RefreshToken) -> bool:
        return BlacklistedToken.objects.filter(token__jti=token["jti"]).exists()

    def _use_up_the_limit(self) -> None:
        for _ in range(LIMIT):
            self.assertEqual(self._refresh("not-a-token").status_code, 401)
        self.assertEqual(self._refresh("not-a-token").status_code, 429)


class RefreshLimitTests(SessionEndTestCase):
    def test_without_a_token_it_is_400_past_the_limit(self) -> None:
        with freeze_time():
            self._use_up_the_limit()
            for body in ({}, {"refresh": ""}, {"refresh": None}, []):
                with self.subTest(body=body):
                    response = self.client.post(REFRESH_URL, body, format="json")
                    self.assertEqual(response.status_code, 400)

    def test_without_a_token_it_is_not_counted(self) -> None:
        with freeze_time():
            for _ in range(LIMIT + 2):
                self.assertEqual(self.client.post(REFRESH_URL).status_code, 400)
            self.assertEqual(
                self._refresh(issue_refresh_token(self.user)).status_code, 200
            )

    def test_with_a_token_it_is_429_past_the_limit(self) -> None:
        with freeze_time():
            self._use_up_the_limit()
            good = issue_refresh_token(self.user)
            self.assertEqual(self._refresh(good).status_code, 429)
            in_body = self.client.post(
                REFRESH_URL, {"refresh": str(good)}, format="json"
            )
            self.assertEqual(in_body.status_code, 429)

    def test_without_csrf_it_is_refused_with_or_without_a_token(self) -> None:
        self.client.credentials()
        self.assertEqual(self.client.post(REFRESH_URL).status_code, 403)
        self.client.cookies["refresh_token"] = str(issue_refresh_token(self.user))
        self.assertEqual(self.client.post(REFRESH_URL).status_code, 403)


class LogoutTests(SessionEndTestCase):
    def _assert_ends(self, access: Optional[str] = None, **headers: str) -> None:
        refresh = issue_refresh_token(self.user)
        other_device = issue_refresh_token(self.user)
        neighbour = issue_refresh_token(self._user("neighbour"))
        self.client.cookies["refresh_token"] = str(refresh)
        if access:
            self.client.cookies["access_token"] = access

        response = self.client.post(LOGOUT_URL, **headers)

        self.assertEqual(response.status_code, 200)
        for name in ("access_token", "refresh_token"):
            self.assertEqual(response.cookies[name]["max-age"], 0)
        self.assertEqual(self._refresh(refresh).status_code, 401)
        self.assertFalse(self._is_blacklisted(other_device))
        self.assertFalse(self._is_blacklisted(neighbour))

    def test_with_only_the_refresh_cookie(self) -> None:
        self._assert_ends()

    def test_with_an_expired_access_cookie(self) -> None:
        self._assert_ends(self._expired_access())

    def test_with_an_unreadable_access_cookie(self) -> None:
        self._assert_ends("nonsense")

    def test_with_an_expired_or_malformed_bearer_header(self) -> None:
        self._assert_ends(HTTP_AUTHORIZATION=f"Bearer {self._expired_access()}")
        User.objects.filter(username="neighbour").delete()
        self._assert_ends(HTTP_AUTHORIZATION="Bearer one two")

    def test_past_the_refresh_limit(self) -> None:
        with freeze_time():
            self._use_up_the_limit()
            refresh = issue_refresh_token(self.user)
            self.client.cookies["refresh_token"] = str(refresh)
            self.client.cookies["access_token"] = self._expired_access()
            self.assertEqual(self.client.post(LOGOUT_URL).status_code, 200)
            self.assertTrue(self._is_blacklisted(refresh))

    def test_without_csrf_it_is_refused_and_ends_nothing(self) -> None:
        refresh = issue_refresh_token(self.user)
        self.client.credentials()
        good = str(AccessToken.for_user(self.user))
        for access in (None, self._expired_access(), good):
            with self.subTest(access=access and access[-6:]):
                self.client.cookies.pop("access_token", None)
                self.client.cookies["refresh_token"] = str(refresh)
                if access:
                    self.client.cookies["access_token"] = access
                response = self.client.post(LOGOUT_URL)
                self.assertEqual(response.status_code, 403)
                self.assertNotIn("refresh_token", response.cookies)
        self.assertFalse(self._is_blacklisted(refresh))

    def test_with_nobody_signed_in_says_what_any_logout_says(self) -> None:
        nobody = self.client.post(LOGOUT_URL)
        self.assertEqual(nobody.status_code, 200)
        spent = issue_refresh_token(self.user)
        spent.blacklist()
        for token in ("nonsense", str(spent), str(issue_refresh_token(self.user))):
            self.client.cookies["refresh_token"] = token
            response = self.client.post(LOGOUT_URL)
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json(), nobody.json())

    def test_a_django_session_outlives_it(self) -> None:
        # As before: /cms/ and /admin/ have a logout of their own.
        self.client.force_login(self.user)
        self.csrf = self.client.get("/api/v1/auth/csrf/").cookies["csrftoken"].value
        self.client.credentials(HTTP_X_CSRFTOKEN=self.csrf)
        self.assertEqual(self.client.post(LOGOUT_URL).status_code, 200)
        self.assertEqual(self.client.get("/api/v1/auth/user/").status_code, 200)
