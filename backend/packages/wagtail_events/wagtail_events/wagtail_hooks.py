"""The "Events" menu of the Wagtail admin: events, reports and categories."""

from django.contrib.auth.models import Permission
from django.urls import path
from django.utils.translation import gettext_lazy as _
from wagtail import hooks
from wagtail.admin.menu import MenuItem
from wagtail.admin.ui.sidebar import LinkMenuItem
from wagtail.admin.viewsets.base import ViewSet, ViewSetGroup
from wagtail.admin.viewsets.model import ModelViewSet

from .admin_forms import EventAdminForm
from .admin_views import (
    DISMISS_ACTION,
    EVENTS,
    REMOVE_ACTION,
    REPORTS,
    CategoryDeleteView,
    DismissReportView,
    EventCreateView,
    EventEditView,
    EventIndexView,
    RemoveEventView,
    ReportListView,
    may_see_reports,
)
from .models import Event, EventCategory, EventReport


class EventViewSet(ModelViewSet):
    """No delete, copy, usage or inspect: the admin removes an event, only
    through the services, and never deletes one. Deleting a member does; see
    "Deleting a member" in the README."""

    model = Event
    name = EVENTS
    url_prefix = "events"
    icon = "date"
    menu_label = _("Events")
    index_view_class = EventIndexView
    add_view_class = EventCreateView
    edit_view_class = EventEditView
    list_filter = ["status", "category"]
    search_backend_name = None
    copy_view_enabled = False
    # The reference index would add work to every write the API makes.
    add_to_reference_index = False
    edit_template_name = "wagtail_events/admin/event_edit.html"

    def get_form_class(self, for_update=False):
        return EventAdminForm

    def get_common_view_kwargs(self, **kwargs):
        # The generic views link to these when they are named.
        unused = dict.fromkeys(["delete_url_name", "usage_url_name"])
        return super().get_common_view_kwargs(**{**kwargs, **unused})

    def get_urlpatterns(self):
        return [
            path("", self.index_view, name="index"),
            path("results/", self.index_results_view, name="index_results"),
            path("new/", self.add_view, name="add"),
            path("edit/<int:pk>/", self.edit_view, name="edit"),
            path("remove/<int:pk>/", RemoveEventView.as_view(), name="remove"),
            path("history/<int:pk>/", self.history_view, name="history"),
            path(
                "history-results/<int:pk>/",
                self.history_results_view,
                name="history_results",
            ),
        ]

    def get_permissions_to_register(self):
        return super().get_permissions_to_register().exclude(codename="delete_event")


class CategoryViewSet(ModelViewSet):
    model = EventCategory
    name = "wagtail_events_categories"
    url_prefix = "events/categories"
    icon = "tag"
    menu_label = _("Categories")
    form_fields = ["name", "slug", "order"]
    list_display = ["name", "slug", "order"]
    delete_view_class = CategoryDeleteView
    copy_view_enabled = False

    # No usage page: it reads the reference index, which events stay out of, so
    # a category in use would claim to have none.
    def get_common_view_kwargs(self, **kwargs):
        return super().get_common_view_kwargs(**{**kwargs, "usage_url_name": None})

    def get_urlpatterns(self):
        return [url for url in super().get_urlpatterns() if url.name != "usage"]


class ReportsMenuItem(MenuItem):
    """Shows how many reports are open. Counted on each render: menu items are
    built once per process."""

    def is_shown(self, request):
        return may_see_reports(request.user)

    def render_component(self, request):
        label = self.label
        count = EventReport.objects.filter(status=EventReport.OPEN).count()
        if count:
            label = f"{label} ({count})"
        return LinkMenuItem(
            self.name,
            label,
            self.url,
            icon_name=self.icon_name,
            classname=self.classname,
            attrs=self.attrs,
        )


class ReportViewSet(ViewSet):
    name = REPORTS
    url_prefix = "events/reports"
    icon = "warning"
    menu_label = _("Reports")
    menu_name = "event-reports"
    menu_item_class = ReportsMenuItem

    def get_urlpatterns(self):
        return [
            path("", ReportListView.as_view(), name="index"),
            path("dismiss/<int:pk>/", DismissReportView.as_view(), name="dismiss"),
        ]


class EventsViewSetGroup(ViewSetGroup):
    menu_label = _("Events")
    menu_icon = "date"
    menu_name = "events-section"
    items = (EventViewSet, ReportViewSet, CategoryViewSet)


@hooks.register("register_admin_viewset")
def register_events_admin():
    return EventsViewSetGroup()


@hooks.register("register_permissions")
def register_report_permissions():
    # Reports are filed by members: none to add here, and none to delete.
    return Permission.objects.filter(
        content_type__app_label="wagtail_events",
        codename__in=["view_eventreport", "change_eventreport"],
    )


@hooks.register("register_log_actions")
def register_event_log_actions(actions):
    actions.register_action(REMOVE_ACTION, _("Remove event"), _("Event removed"))
    actions.register_action(DISMISS_ACTION, _("Dismiss report"), _("Report dismissed"))
