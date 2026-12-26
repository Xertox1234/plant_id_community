import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/utils/event_zones.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

void main() {
  test('groups_the_zones_by_country', () {
    expect(
      [
        for (final group in zoneGroups)
          (group.code, group.country, group.zones.length),
      ],
      [('CA', 'Canada', 8), ('US', 'United States', 7), ('MX', 'Mexico', 5)],
    );
    expect(zoneGroups.first.zones.first, (
      id: 'America/St_Johns',
      label: 'St. John’s (Newfoundland Time)',
    ));
  });

  test('every_zone_is_listed_once_and_is_a_real_one', () {
    tz_data.initializeTimeZones();
    final ids = [
      for (final group in zoneGroups)
        for (final zone in group.zones) zone.id,
    ];
    expect(ids.toSet(), hasLength(ids.length));
    expect(tz.timeZoneDatabase.locations.keys, containsAll(ids));
  });

  test('a_listed_zone_tells_the_country', () {
    expect(zoneCountry('America/Edmonton'), 'CA');
    expect(zoneCountry('Pacific/Honolulu'), 'US');
    expect(zoneCountry('America/Tijuana'), 'MX');
    for (final zone in ['America/Detroit', 'Asia/Tokyo', '']) {
      expect(zoneCountry(zone), isNull, reason: zone);
    }
  });

  test('a_listed_zone_has_its_own_label', () {
    expect(zoneLabel('America/Edmonton'), 'Edmonton, Calgary (Mountain Time)');
    expect(zoneLabel('America/Cancun'), 'Cancún');
  });

  test('a_zone_that_is_not_listed_goes_by_its_city', () {
    expect(zoneLabel('America/Detroit'), 'Detroit');
    expect(zoneLabel('America/Argentina/Buenos_Aires'), 'Buenos Aires');
    expect(zoneLabel('America/Port_of_Spain'), 'Port of Spain');
    expect(zoneLabel('UTC'), 'UTC');
  });
}
