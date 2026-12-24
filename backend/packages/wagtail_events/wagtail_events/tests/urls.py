"""The API's routes on their own, as the package tests mount them."""

from django.urls import include, path

urlpatterns = [path("", include("wagtail_events.api.urls"))]
