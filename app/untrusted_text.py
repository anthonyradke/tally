"""Which characters count as hidden in text from outside (a bank's line, a name the connector sends), shared by the
connector routes and Ask's read-only tools. No imports from the app, so any module can use it."""
from __future__ import annotations
import unicodedata
from typing import Optional

# Control, format (bidi marks, zero-width characters), private-use, surrogate and unassigned code points, and the
# line/paragraph separators: none of them belongs in a name, and most are invisible.
REFUSED = {"Cc", "Cf", "Co", "Cs", "Cn", "Zl", "Zp"}
ZWJ = "\u200d"
# Characters that show as nothing (or a blank) but aren't whitespace: the Braille blank and the Hangul fillers.
BLANKS = {"\u115f", "\u1160", "\u2800", "\u3164", "\uffa0"}


def selector(ch: str) -> bool:
    """A variation selector (U+FE00-FE0F, or the supplementary U+E0100-E01EF)."""
    return 0xFE00 <= ord(ch) <= 0xFE0F or 0xE0100 <= ord(ch) <= 0xE01EF


def emoji_selector(v: str, i: int) -> bool:
    """U+FE00-FE0F right after a symbol (an emoji's text or picture style) is the one place a selector belongs."""
    return 0xFE00 <= ord(v[i]) <= 0xFE0F and i > 0 and unicodedata.category(v[i - 1]) == "So"


def clean(v: Optional[str], limit: int) -> Optional[str]:
    """A bank's raw text made safe to hand out: NFC, every character in REFUSED and every blank in BLANKS replaced
    by a space, variation selectors dropped (but U+FE00-FE0F right after a symbol), whitespace runs collapsed to one
    space, then cut to `limit`. None (or nothing left) is None."""
    if v is None:
        return None
    v = unicodedata.normalize("NFC", str(v))
    v = "".join(" " if unicodedata.category(ch) in REFUSED or ch in BLANKS
                else "" if selector(ch) and not emoji_selector(v, i) else ch for i, ch in enumerate(v))
    return " ".join(v.split())[:limit] or None
