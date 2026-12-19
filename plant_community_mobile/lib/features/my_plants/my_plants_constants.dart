/// Limits and copy shared by My Plants' data layer and screens.
///
/// The limits mirror the server's, so a value the phone accepts is never
/// rejected as `invalid_payload` after the fact:
/// - `WATERING_DAYS_RANGE` and `FERTILIZING_DAYS_RANGE` in
///   `backend/apps/plant_identification/constants.py`;
/// - `PlantEditSerializer` (`common_name` max_length 200, `notes` max_length
///   5000) in `backend/apps/garden_calendar/api/my_plants_serializers.py`.
library;

/// Watering interval in days, inclusive (`WATERING_DAYS_RANGE`).
const int wateringDaysMin = 1;
const int wateringDaysMax = 60;

/// Fertilizing interval in days, inclusive (`FERTILIZING_DAYS_RANGE`).
/// [fertilizingDaysOff] (0) stops feeding and is allowed besides the range.
const int fertilizingDaysMin = 7;
const int fertilizingDaysMax = 180;
const int fertilizingDaysOff = 0;

/// `PlantEditSerializer.common_name` max_length.
const int commonNameMaxLength = 200;

/// `PlantEditSerializer.notes` max_length.
const int notesMaxLength = 5000;

/// The statuses the owner can set by hand (`MY_PLANTS_HAND_HEALTH`), with the
/// label `HEALTH_LABELS_MY_PLANTS` gives each. Screens show the mirror's own
/// `health.label`; this map is only for a pending overlay.
const Map<String, String> handHealthLabels = {
  'thriving': 'Thriving',
  'healthy': 'Healthy',
  'fair': 'Needs attention',
  'struggling': 'Struggling',
};

/// Every status a plant's health history can hold, with its label
/// (`HEALTH_LABELS_MY_PLANTS` in `backend/apps/garden_calendar/constants.py`).
/// History entries carry the status only; the screen labels them with this.
const Map<String, String> healthHistoryLabels = {
  ...handHealthLabels,
  'diseased': 'Needs attention',
  'pest_damage': 'Needs attention',
  'dying': 'Struggling',
  'dead': 'Struggling',
};

/// The mirror document version this build was written against
/// (`MIRROR_SCHEMA_VERSION`).
const int myPlantsMirrorSchema = 1;

/// The flush endpoint. `ApiService.baseUrl` already ends in `/api/v1`.
const String myPlantsFlushPath = '/calendar/api/my-plants/actions/flush/';

/// How long a one-tap care log ("Watered", "Fed") can be undone before it
/// is written to the outbox.
const Duration myPlantsUndoWindow = Duration(seconds: 4);

/// Calls to `flush()` within this window share one POST.
const Duration myPlantsFlushCoalesce = Duration(seconds: 2);

/// An applied action keeps its overlay at most this long while waiting for
/// its plant's mirror to be rebuilt.
const Duration myPlantsAppliedBackstop = Duration(minutes: 2);

/// `SharedPreferences` key of the rejected action ids already shown.
const String seenRejectionsKey = 'my_plants.seen_rejections';

/// How many seen rejection ids are kept (oldest dropped first).
const int seenRejectionsCap = 200;

/// Reason of a notice for a write the Firestore rules refused.
const String writeRefusedReason = 'write_refused';

/// Plain-words copy for a rejected (or refused) action's reason.
String rejectionMessage(String reason) => switch (reason) {
  'plant_gone' => "That plant was removed, so the change wasn't saved.",
  'invalid_payload' || writeRefusedReason => "That change couldn't be saved.",
  'not_undecided' => 'That scan was already handled.',
  _ => "A change couldn't be saved.",
};
