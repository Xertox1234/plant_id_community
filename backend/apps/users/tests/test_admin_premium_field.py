"""Staff can grant premium in the user admin."""

import pytest
from django.contrib.admin import site
from django.contrib.auth import get_user_model

pytestmark = pytest.mark.django_db

User = get_user_model()


def test_user_admin_form_can_set_is_premium(rf):
    member = User.objects.create_user(username="member", email="m@example.com")
    request = rf.get("/")
    request.user = User.objects.create_superuser(
        username="boss", email="boss@example.com"
    )
    model_admin = site._registry[User]
    form_class = model_admin.get_form(request, member, change=True)
    unbound = form_class(instance=member)
    data = {
        name: unbound.get_initial_for_field(field, name)
        for name, field in unbound.fields.items()
    }
    data = {name: value for name, value in data.items() if value not in (None, False)}
    data["date_joined_0"] = f"{member.date_joined:%Y-%m-%d}"
    data["date_joined_1"] = f"{member.date_joined:%H:%M:%S}"

    form = form_class({**data, "is_premium": "on"}, instance=member)

    assert form.is_valid(), form.errors
    form.save()
    member.refresh_from_db()
    assert member.is_premium is True


def test_premium_has_its_own_fieldset_that_mentions_staff(rf):
    member = User.objects.create_user(username="member")
    fieldsets = dict(site._registry[User].get_fieldsets(rf.get("/"), member))

    assert fieldsets["Premium"]["fields"] == ("is_premium",)
    assert "Staff" in fieldsets["Premium"]["description"]
