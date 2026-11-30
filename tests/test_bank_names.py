"""Names that read like the bank's own text, and cleaner ones (bank_names). All names are made up."""
from __future__ import annotations
from app.bank_names import alike, norm, split, tidy, towns, vocabulary, weak

PLACES = frozenset({"springfield", "lakeview"})


def test_weak_names():
    assert weak("Www.goldencanyon.com") == "web"
    assert weak("Ach Pmt") == "jargon" and weak("Online Transfer To Chk") == "jargon"
    assert weak("Goldencanyonsaloon") == "joined"
    assert weak("Burger Barn 6395") == "number" and weak("Burger Barn #12") == "number"
    assert weak("Corner Gaslakeview", PLACES) == "town"
    assert weak("Corner Gas Springfield", PLACES) == "town"
    assert weak("Skyline Cafe GmbH") == "legal" and weak("Skyline Cafe, Inc.") == "legal"
    assert weak("ROYAL TOASTERS") == "caps"


def test_names_that_read_fine():
    for name in ("Blue Bottle Coffee", "Studio 254", "Level42", "7-Eleven", "BMW USA", "IKEA", "1-800-Flowers",
                 "Corner Market (Springfield)", "Ticketmaster", "Zelle to Pat Lee", "Acme Corp", ""):
        assert weak(name, PLACES) is None, name


def test_towns_are_learned_from_two_merchants():
    raws = ["AplPay CORNER GAS SPRINGFIELD CO", "BURGER BARN SPRINGFIELD CO", "DIAMOND SHAMLAKEVIEW CO",
            "DIAMOND SHAMLAKEVIEW CO", "SKYLINE LAKEVIEW CO"]
    # SHAMLAKEVIEW is one merchant's line twice: never a town. LAKEVIEW ends only one other merchant's line.
    assert towns(raws) == {"springfield"}
    assert towns(raws + ["TOAST HOUSE LAKEVIEW CO"]) == {"springfield", "lakeview"}


def test_split_needs_known_words():
    assert split("goldencanyon") == ["golden", "canyon"]
    assert split("sundowntavern") == ["sundown", "tavern"]  # fewest pieces: not sun down tavern
    assert split("zqxwvut") is None and split("golden") is None
    assert split("brightquokka", vocabulary(["Quokka Rides"])) == ["bright", "quokka"]


def test_tidy():
    assert tidy("Www.goldencanyon.com") == "Golden Canyon"
    assert tidy("store.goldencanyon.at") == "Golden Canyon"
    assert tidy("Goldencanyonsaloon") == "Golden Canyon Saloon"
    assert tidy("Diamond Shamspringfield", PLACES) == "Diamond Sham"
    assert tidy("Corner Gas Springfield", PLACES) == "Corner Gas"
    assert tidy("Burger Barn 6395") == "Burger Barn"
    assert tidy("Skyline Cafe GmbH") == "Skyline Cafe"
    assert tidy("ROYAL TOASTERS") == "Royal Toasters"
    assert tidy("Aq Springfield", PLACES) is None  # two letters say nothing
    assert tidy("Ach Pmt") is None
    assert tidy("Blue Bottle Coffee") is None


def test_norm_and_alike():
    assert norm("Skyline Cafe, LLC") == norm("skyline café".replace("é", "e")) == norm("The Skyline Cafe")
    assert norm("Chick-n-Go") == norm("Chick N Go")
    assert alike("Corner Gas", "Corner Gas Station") and alike("Goldencanyonsaloon", "Golden Canyon Saloon")
    assert not alike("Pebble Games", "Toast House")
