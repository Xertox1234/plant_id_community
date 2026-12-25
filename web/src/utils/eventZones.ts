/**
 * The time zones offered on the event form, by country. Written out, not taken
 * from the browser: its names differ with the age of its zone data.
 */
const ZONES: Record<string, [name: string, zones: [id: string, label: string][]]> = {
  CA: [
    'Canada',
    [
      ['America/St_Johns', 'St. John’s (Newfoundland Time)'],
      ['America/Halifax', 'Halifax, Moncton (Atlantic Time)'],
      ['America/Toronto', 'Toronto, Montreal (Eastern Time)'],
      ['America/Winnipeg', 'Winnipeg (Central Time)'],
      ['America/Regina', 'Regina, Saskatoon (Saskatchewan Time)'],
      ['America/Edmonton', 'Edmonton, Calgary (Mountain Time)'],
      ['America/Vancouver', 'Vancouver, Victoria (Pacific Time)'],
      ['America/Whitehorse', 'Whitehorse (Yukon Time)'],
    ],
  ],
  US: [
    'United States',
    [
      ['America/New_York', 'New York, Miami (Eastern Time)'],
      ['America/Chicago', 'Chicago, Dallas (Central Time)'],
      ['America/Denver', 'Denver, Salt Lake City (Mountain Time)'],
      ['America/Phoenix', 'Phoenix, Tucson (Arizona Time)'],
      ['America/Los_Angeles', 'Los Angeles, Seattle (Pacific Time)'],
      ['America/Anchorage', 'Anchorage (Alaska Time)'],
      ['Pacific/Honolulu', 'Honolulu (Hawaii Time)'],
    ],
  ],
  MX: [
    'Mexico',
    [
      ['America/Mexico_City', 'Mexico City, Guadalajara'],
      ['America/Cancun', 'Cancún'],
      ['America/Mazatlan', 'Mazatlán, La Paz'],
      ['America/Hermosillo', 'Hermosillo'],
      ['America/Tijuana', 'Tijuana, Mexicali'],
    ],
  ],
};

export const ZONE_GROUPS = Object.values(ZONES);

/** The code of the country a listed zone is offered under; unknown for any other. */
export function zoneCountry(zone: string): string | undefined {
  return Object.keys(ZONES).find((code) => ZONES[code][1].some(([id]) => id === zone));
}

/** "Edmonton, Calgary (Mountain Time)", or "Detroit" for a zone that is not listed. */
export const zoneLabel = (zone: string) =>
  ZONE_GROUPS.flatMap(([, zones]) => zones).find(([id]) => id === zone)?.[1] ?? zoneCity(zone);

/** "Detroit", for a zone that is not listed. */
export const zoneCity = (zone: string) => zone.split('/').at(-1)?.replaceAll('_', ' ') ?? zone;
