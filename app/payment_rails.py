"""Payment app names and aliases shared by bank matching, Check-In and lending."""
import re

RAILS = (
    ("Venmo", re.compile(r"\bVENMO\b", re.I)),
    ("Zelle", re.compile(r"\bZELLE\b", re.I)),
    ("Cash App", re.compile(r"\bCASH ?APP\b|\bSQUARE CASH\b|\bSQC\*", re.I)),
    ("PayPal", re.compile(r"\bPAYPAL\b|^PP\*", re.I)),
    ("Apple Cash", re.compile(r"\bAPPLE CASH\b", re.I)),
)
PERSON_RAILS = frozenset(label for label, _ in RAILS)


def payment_app(text: str) -> str | None:
    return next((label for label, pattern in RAILS if pattern.search(text)), None)
