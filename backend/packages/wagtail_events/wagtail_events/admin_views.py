"""The admin's views. Every write goes through ``services``; each view here
checks its own permission and records what was done in Wagtail's log."""

from typing import Any
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.db import transaction
from django.db.models import (
    Case,
    Count,
    IntegerField,
    OuterRef,
    ProtectedError,
    Subquery,
    Value,
    When,
)
from django.db.models.functions import Coalesce
from django.shortcuts import get_object_or_404, redirect
from django.template.response import TemplateResponse
from django.urls import reverse
from django.utils import timezone
from django.utils.dates import WEEKDAYS
from django.utils.formats import date_format
from django.utils.translation import gettext
from django.utils.translation import gettext_lazy as _
from django.views.generic import ListView, TemplateView, View
from wagtail.admin import messages
from wagtail.admin.paginator import WagtailPaginator
from wagtail.admin.ui.tables import Column
from wagtail.admin.utils import get_valid_next_url_from_request
from wagtail.admin.views import generic
from wagtail.admin.views.generic.base import WagtailAdminTemplateMixin
from wagtail.admin.views.generic.permissions import PermissionCheckedMixin
from wagtail.admin.widgets.button import Button
from wagtail.log_actions import log
from wagtail.permissions import policy_registry

from .admin_forms import Stale, Unchanged
from .form_mapping import MESSAGES, form_values
from .models import Event, EventDate, EventReport
from .places import COUNTRIES, REGIONS
from .services import EventError, dismiss_report, remove_event

REMOVE_ACTION = "wagtail_events.remove"
DISMISS_ACTION = "wagtail_events.dismiss"
# The URL names of the viewsets in ``wagtail_hooks``.
EVENTS = "wagtail_events"
REPORTS = "wagtail_events_reports"


# --- The list ----------------------------------------------------------------


def _host_name(event: Event) -> str:
    return event.host.get_username() if event.host else gettext("Deleted account")


def _can_be_removed(event: Event) -> bool:
    """A removed event only while a report on it is open: it was taken down
    with its host's account and held for that report (``erasure``)."""
    return (
        event.status != Event.REMOVED
        or event.reports.filter(status=EventReport.OPEN).exists()
    )


def _next_date(event: Any) -> str:
    """The next date on the event's own clock, naming the zone."""
    if event.next_date is None:
        return ""
    local = event.next_date.astimezone(ZoneInfo(event.timezone))
    wanted = "DATE_FORMAT" if event.all_day else "DATETIME_FORMAT"
    return f"{date_format(local, wanted)} ({event.timezone})"


def may_see_reports(user) -> bool:
    policy = policy_registry.get_by_type(EventReport)
    return bool(policy.user_has_permission(user, "view"))


def _repeat_rule(event: Event) -> str:
    # A repeating event always has an end; the column is null only without one.
    if not event.repeat_interval or event.repeat_until is None:
        return ""
    return gettext("%(how_often)s on %(days)s until %(until)s") % {
        "how_often": event.get_repeat_interval_display(),
        "days": ", ".join(str(WEEKDAYS[day]) for day in event.repeat_weekdays),
        "until": date_format(event.repeat_until, "DATE_FORMAT"),
    }


class EventIndexView(generic.IndexView):
    # Not "view": no view permission is offered for events.
    any_permission_required = ["add", "change"]
    default_ordering = "-created_at"

    @property
    def search_fields(self):
        return ["title", f"host__{get_user_model().USERNAME_FIELD}", "city"]

    @property
    def list_display(self):
        columns = [
            "title",
            Column("host", label=_("Host"), accessor=_host_name),
            "category",
            Column("next_date", label=_("Next date"), accessor=_next_date),
            "status",
        ]
        if may_see_reports(self.request.user):
            columns.append(Column("open_reports", label=_("Open reports")))
        return columns

    def get_base_queryset(self):
        upcoming = EventDate.objects.filter(
            event=OuterRef("pk"), ends_at__gt=timezone.now(), cancelled_at=None
        ).order_by("starts_at")
        queryset = Event.objects.select_related("host", "category").annotate(
            next_date=Subquery(upcoming.values("starts_at")[:1])
        )
        if not may_see_reports(self.request.user):
            return queryset
        open_reports = (
            EventReport.objects.filter(event=OuterRef("pk"), status=EventReport.OPEN)
            .order_by()
            .values("event")
            .annotate(total=Count("pk"))
        )
        return queryset.annotate(
            open_reports=Coalesce(Subquery(open_reports.values("total")), 0)
        )

    def order_queryset(self, queryset):
        # Tie-break by id, so that pages never overlap.
        return queryset.order_by(self.ordering, "-pk")


# --- Creating and editing ----------------------------------------------------


class EventFormMixin:
    """The create and edit views share one way of saving: through the form,
    with a refusal shown on it."""

    def get_form_kwargs(self):
        # A mixin: the generic view it is mixed into supplies these methods.
        kwargs = super().get_form_kwargs()  # type: ignore[misc]
        kwargs["actor"] = self.request.user  # type: ignore[attr-defined]
        return kwargs

    def form_valid(self, form):
        try:
            return super().form_valid(form)  # type: ignore[misc]
        except EventError as error:
            form.add_service_error(error)
        except Stale:
            form.add_error(
                None,
                _(
                    "This event was changed since you opened it. Reload the page "
                    "to see the latest version."
                ),
            )
        self.produced_error_message = self.get_error_message()  # type: ignore[attr-defined]
        return self.form_invalid(form)  # type: ignore[attr-defined]


class EventCreateView(EventFormMixin, generic.CreateView):
    def save_instance(self):
        event = self.form.save()
        log(instance=event, action="wagtail.create", user=self.request.user)
        return event

    def get_success_buttons(self):
        if not self.user_has_permission("change"):
            return []
        return super().get_success_buttons()


class EventEditView(EventFormMixin, generic.EditView):
    changed = True

    def get_queryset(self):
        return Event.objects.select_related("host", "category", "cover")

    def get(self, request, *args, **kwargs):
        self.object = self.get_object()
        if self.object.status != Event.LIVE:
            return self._read_only()
        # As the parent's get() does, without loading the event again.
        return self.render_to_response(self.get_context_data())

    def post(self, request, *args, **kwargs):
        self.object = self.get_object()
        if self.object.status != Event.LIVE:
            # What the services would say; the page then shows the status.
            messages.error(request, MESSAGES["not_live"])
            return redirect(self.edit_url_name, self.object.pk)
        return super().post(request, *args, **kwargs)

    def save_instance(self):
        try:
            event = self.form.save()
        except Unchanged:
            self.changed = False
            return self.object
        log(instance=event, action="wagtail.edit", user=self.request.user)
        return event

    def get_success_message(self):
        if not self.changed:
            return gettext("Nothing was changed.")
        return super().get_success_message()

    @property
    def header_more_buttons(self):
        url = reverse(f"{EVENTS}:remove", args=[self.object.pk])
        return [Button(_("Remove event"), url=url, icon_name="bin")]

    def _read_only(self):
        """The page of an event that is not live: what it holds, and no form."""
        event = self.object
        remove_url = None
        if _can_be_removed(event):
            remove_url = reverse(f"{EVENTS}:remove", args=[event.pk])
        context = {
            "breadcrumbs_items": self.get_breadcrumbs_items(),
            "header_title": event.title,
            "header_icon": self.header_icon,
            "event": event,
            "host_name": _host_name(event),
            "dates": form_values(event),
            "place": ", ".join(
                filter(
                    None,
                    [
                        event.venue_name,
                        event.address,
                        event.city,
                        REGIONS.get(event.country, {}).get(event.region, event.region),
                        COUNTRIES.get(event.country, event.country),
                    ],
                )
            ),
            "repeats": _repeat_rule(event),
            "remove_url": remove_url,
        }
        return TemplateResponse(
            self.request, "wagtail_events/admin/event_read_only.html", context
        )


# --- Removing and dismissing -------------------------------------------------


class RemoveEventView(PermissionCheckedMixin, WagtailAdminTemplateMixin, TemplateView):
    model = Event
    permission_required = "change"
    template_name = "wagtail_events/admin/confirm_remove.html"
    page_title = _("Remove event")
    header_icon = "bin"

    def get_breadcrumbs_items(self):
        events = {"url": reverse(f"{EVENTS}:index"), "label": _("Events")}
        return self.breadcrumbs_items + [events, {"url": "", "label": self.page_title}]

    def get(self, request, pk):
        event = get_object_or_404(Event, pk=pk)
        if not _can_be_removed(event):
            return self._already_removed()
        self.event = event
        return self.render_to_response(self.get_context_data())

    def post(self, request, pk):
        with transaction.atomic():
            # Locked, so that two staff cannot both remove it.
            event = get_object_or_404(Event.objects.select_for_update(), pk=pk)
            if not _can_be_removed(event):
                return self._already_removed()
            remove_event(event, actor=request.user)
            log(instance=event, action=REMOVE_ACTION, user=request.user)
        messages.success(
            request, gettext("Event '%(title)s' removed.") % {"title": event.title}
        )
        return redirect(self._next_url())

    def get_context_data(self, **kwargs):
        return super().get_context_data(
            event=self.event,
            next_url=self._next_url(),
            breadcrumbs_items=self.get_breadcrumbs_items(),
            **kwargs,
        )

    def _already_removed(self):
        messages.info(self.request, gettext("This event has already been removed."))
        return redirect(self._next_url())

    def _next_url(self) -> str:
        """Back to where the remover came from, never off the site."""
        return get_valid_next_url_from_request(self.request) or reverse(
            f"{EVENTS}:index"
        )


class DismissReportView(PermissionCheckedMixin, View):
    model = EventReport
    permission_required = "change"

    def post(self, request, pk):
        report = get_object_or_404(EventReport, pk=pk)
        with transaction.atomic():
            # The event first, as the services lock, then the report's status.
            event = Event.objects.select_for_update().get(pk=report.event_id)
            report.refresh_from_db(fields=["status"])
            if report.status == EventReport.OPEN:
                dismiss_report(report, actor=request.user)
                log(
                    instance=event,
                    action=DISMISS_ACTION,
                    user=request.user,
                    data={"report_id": report.pk},
                )
                messages.success(request, gettext("Report dismissed."))
            else:
                messages.info(request, gettext("This report is already resolved."))
        if not may_see_reports(request.user):
            return redirect("wagtailadmin_home")
        return redirect(
            get_valid_next_url_from_request(request) or reverse(f"{REPORTS}:index")
        )


class ReportListView(PermissionCheckedMixin, WagtailAdminTemplateMixin, ListView):
    model = EventReport
    permission_required = "view"
    template_name = "wagtail_events/admin/report_list.html"
    page_title = _("Event reports")
    header_icon = "warning"
    paginate_by = 20
    paginator_class = WagtailPaginator

    def get_queryset(self):
        closed = Case(
            When(status=EventReport.OPEN, then=Value(0)),
            default=Value(1),
            output_field=IntegerField(),
        )
        return EventReport.objects.select_related(
            "event", "reporter", "resolved_by"
        ).order_by(closed, "-created_at", "-pk")

    def paginate_queryset(self, queryset, page_size):
        paginator = self.get_paginator(queryset, page_size)
        page = paginator.get_page(self.request.GET.get("p"))
        return paginator, page, page.object_list, page.has_other_pages()

    def get_breadcrumbs_items(self):
        return self.breadcrumbs_items + [{"url": "", "label": self.page_title}]

    def get_context_data(self, **kwargs):
        context = super().get_context_data(**kwargs)
        events = policy_registry.get_by_type(Event)
        context.update(
            breadcrumbs_items=self.get_breadcrumbs_items(),
            elided_page_range=context["paginator"].get_elided_page_range(
                context["page_obj"].number
            ),
            index_url=reverse(f"{REPORTS}:index"),
            can_open_events=events.user_has_permission(self.request.user, "change"),
            can_dismiss=self.user_has_permission("change"),
        )
        return context


# --- Categories --------------------------------------------------------------


class CategoryDeleteView(generic.DeleteView):
    """Refuses a category that events use, which the database would too."""

    def get(self, request, *args, **kwargs):
        if self.object.events.exists():
            return self._refuse()
        return super().get(request, *args, **kwargs)

    def post(self, request, *args, **kwargs):
        if self.object.events.exists():
            return self._refuse()
        try:
            return super().post(request, *args, **kwargs)
        except ProtectedError:  # An event took it since the check.
            return self._refuse()

    def _refuse(self):
        messages.error(
            self.request,
            gettext(
                "'%(name)s' has events, so it cannot be deleted. Move them to "
                "another category first."
            )
            % {"name": self.object.name},
        )
        return redirect(self.index_url_name)
