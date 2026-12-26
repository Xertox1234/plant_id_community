/// The time zones offered on the event form, by country. Ported from
/// web/src/utils/eventZones.ts.
library;

typedef EventZone = ({String id, String label});
typedef ZoneGroup = ({String code, String country, List<EventZone> zones});

const List<ZoneGroup> zoneGroups = [
  (
    code: 'CA',
    country: 'Canada',
    zones: [
      (id: 'America/St_Johns', label: 'St. John’s (Newfoundland Time)'),
      (id: 'America/Halifax', label: 'Halifax, Moncton (Atlantic Time)'),
      (id: 'America/Toronto', label: 'Toronto, Montreal (Eastern Time)'),
      (id: 'America/Winnipeg', label: 'Winnipeg (Central Time)'),
      (id: 'America/Regina', label: 'Regina, Saskatoon (Saskatchewan Time)'),
      (id: 'America/Edmonton', label: 'Edmonton, Calgary (Mountain Time)'),
      (id: 'America/Vancouver', label: 'Vancouver, Victoria (Pacific Time)'),
      (id: 'America/Whitehorse', label: 'Whitehorse (Yukon Time)'),
    ],
  ),
  (
    code: 'US',
    country: 'United States',
    zones: [
      (id: 'America/New_York', label: 'New York, Miami (Eastern Time)'),
      (id: 'America/Chicago', label: 'Chicago, Dallas (Central Time)'),
      (id: 'America/Denver', label: 'Denver, Salt Lake City (Mountain Time)'),
      (id: 'America/Phoenix', label: 'Phoenix, Tucson (Arizona Time)'),
      (id: 'America/Los_Angeles', label: 'Los Angeles, Seattle (Pacific Time)'),
      (id: 'America/Anchorage', label: 'Anchorage (Alaska Time)'),
      (id: 'Pacific/Honolulu', label: 'Honolulu (Hawaii Time)'),
    ],
  ),
  (
    code: 'MX',
    country: 'Mexico',
    zones: [
      (id: 'America/Mexico_City', label: 'Mexico City, Guadalajara'),
      (id: 'America/Cancun', label: 'Cancún'),
      (id: 'America/Mazatlan', label: 'Mazatlán, La Paz'),
      (id: 'America/Hermosillo', label: 'Hermosillo'),
      (id: 'America/Tijuana', label: 'Tijuana, Mexicali'),
    ],
  ),
];

/// The code of the country a listed zone is offered under; null for any other.
String? zoneCountry(String zone) => zoneGroups
    .where((group) => group.zones.any((one) => one.id == zone))
    .firstOrNull
    ?.code;

/// "Edmonton, Calgary (Mountain Time)", or "Detroit" for a zone that is not
/// listed.
String zoneLabel(String zone) =>
    zoneGroups
        .expand((group) => group.zones)
        .where((one) => one.id == zone)
        .firstOrNull
        ?.label ??
    zone.split('/').last.replaceAll('_', ' ');
