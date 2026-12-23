import pytest
from wagtail_events.places import COUNTRIES, REGIONS, city_key


def test_city_key_ignores_case_accents_and_spacing():
    assert city_key("CA", "AB", "  CALGARY ") == "CA|AB|calgary"
    assert city_key("CA", "QC", "Montréal") == city_key("CA", "QC", "montreal")


def test_city_key_collapses_inner_whitespace():
    assert city_key("CA", "AB", "Red \t  Deer") == "CA|AB|red deer"


def test_countries_are_canada_united_states_and_mexico():
    assert COUNTRIES == {"CA": "Canada", "US": "United States", "MX": "Mexico"}
    assert set(REGIONS) == set(COUNTRIES)


@pytest.mark.parametrize(
    "country, count, codes",
    [
        ("CA", 13, {"AB", "BC", "NL", "NT", "NU", "QC", "YT"}),
        ("US", 51, {"CA", "DC", "NY", "TX"}),
        ("MX", 32, {"AGU", "BCN", "CMX", "MEX", "NLE", "ROO", "ZAC"}),
    ],
)
def test_every_region_is_listed_by_its_iso_suffix(country, count, codes):
    assert len(REGIONS[country]) == count
    assert codes <= set(REGIONS[country])
    assert len(set(REGIONS[country].values())) == count
