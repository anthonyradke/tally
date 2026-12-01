"""What a bank row is called. The merchant's words in a bank's line (`clean`, `keys`, `name_for`), whether a name
still reads like the bank's own text (`weak`), and a cleaner name where one can be worked out (`tidy`).

Towns are learned, never listed: a word that sits just before a state code in the lines of two or more different
merchants is a town (`towns`), so "SHAMLAKEVIEW" in one line is a name with the town fused onto it when "LAKEVIEW" ends
other merchants' lines. Run-together words are split only when every piece is a known word (`split`): common words
(name_words.py) plus the words of your own entries' names and the bank's merchant names."""
from __future__ import annotations
import re
from typing import Iterable, Optional

from .bank_nameless import nameless, sender
from .name_words import WORDS

_PREFIX = re.compile(
    r"^(SQ ?\*|TST\* ?|SP \*?|PAYPAL \*|PP\*|POS (DEBIT|PURCHASE) |DEBIT CARD PURCHASE |CHECKCARD \d+ |"
    r"(RECURRING )?PURCHASE AUTHORIZED ON \d\d/\d\d |ACH (DEBIT|CREDIT) |DBT CRD \d+ |IN \*)+")
_STATES = set("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC "
              "ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC".split())


def clean(raw: str) -> str:
    """A bank's line reduced to the words that name the merchant: no card-network prefixes, store numbers, dates,
    phone numbers or trailing state."""
    s = re.sub(r"\s+", " ", (raw or "").upper()).strip()
    s = _PREFIX.sub("", s)
    words = [w for w in re.split(r"[^A-Z0-9&']+", s) if w and not re.search(r"\d", w)]
    while len(words) > 1 and words[-1] in _STATES:
        words.pop()
    return " ".join(words[:4])


# Words that name how money moved, not who it went to: a line made only of these (CHECK 1041 and CHECK 1042 both
# clean to CHECK; VENMO, ATM WITHDRAWAL, ONLINE TRANSFER) says nothing about what the next one is for.
_GENERIC = set("CHECK CHECKS VENMO ZELLE ATM ONLINE TRANSFER TRANSFERS XFER XFR DEPOSIT DEPOSITS WITHDRAWAL WITHDRAW "
               "MOBILE FROM TO CASH APP DEBIT CREDIT ACH EXTERNAL INTERNAL SAV SAVINGS CHK CHECKING POS CASHOUT "
               "INSTANT WEB PPD CCD TRANSACTION BANKING BANK REF PAYPAL SQUARE PAY PAYMENT AUTOPAY BRANCH TELLER FUNDS "
               "E ID INST ELECTRONIC EDEPOSIT REMOTE IMAGE SHARE DRAFT".split())


def _generic(text: str) -> bool:
    return bool(text) and all(w in _GENERIC for w in text.split())


def keys(r) -> list[str]:
    """Ways to recognise the same merchant, most specific first. A generic line or merchant (a check, Venmo, an ATM)
    is no merchant at all: nothing is learned from it, so one check filed as rent doesn't make every check rent. Nor
    is text that names nobody (bank_nameless: "AplPay STORE <town>", a bare deposit, a processor alone). A wire or
    real-time payment is known by its sender, never by the words every such line starts with."""
    if nameless(r):
        return []
    out = []
    merchant = clean(r["merchant"]) if r["merchant"] else ""
    if r["entity"] and not _generic(merchant):
        out.append("e:" + r["entity"])
    if r["merchant"] and not _generic(merchant):
        out.append("m:" + merchant)
    if who := sender(r["raw"]):
        out.append("s:" + who.upper())
    elif (c := clean(r["raw"])) and not _generic(c):
        out.append("d:" + c)
    return out


def _title(s: str) -> str:
    return " ".join(w if any(ch.isdigit() for ch in w) else w.capitalize() for w in s.split())


def name_for(r) -> str:
    return (r["merchant"] or r["counterparty"] or sender(r["raw"]) or _title(clean(r["raw"])) or r["raw"][:60]
            or "Bank entry")


# ---------- names that still read like the bank's text ----------

_WEB = re.compile(r"^(https?://)?www\.|https?://|\w\.(com|net|org|io|co|us|at|de|uk|ca|app|tv|gg|me|shop|store)\b", re.I)
# Bank shorthand: payment, check(ing), transfer, ACH and the codes banks put around them.
JARGON = set("PMT PMTS PYMT CHK XFER XFR ACH POS DBT CRD TRF PPD CCD DES INDN ORIG SEC EPAY EPAYMENT RECD CONTR ABA "
             "PURCH WDRL TXN".split())
_LEGAL = re.compile(r"(,\s*(inc|llc|ltd|corp|co)|\s+(inc|llc|l\.l\.c|ltd|gmbh))\.?$", re.I)  # "Acme Corp" is a name
_LEGAL_ANY = re.compile(r"[,\s]+(inc|llc|l\.l\.c|ltd|gmbh|corp|corporation|co|company|plc|ag)\.?$", re.I)
_NUMBER = re.compile(r"#\s?\d|^#")
_STORE_NO = re.compile(r"#?[A-Za-z]?-?\d{4,}|#\d+")  # "Studio 254" keeps its number

WHY = {"web": "The name is a web address.", "jargon": "The name is bank shorthand.",
       "joined": "The name runs its words together.", "number": "The name has a store number in it.",
       "town": "The name has a town stuck to it.", "legal": "The name ends in a company suffix.",
       "caps": "The name is the bank’s all-caps text."}


def _words(name: str) -> list[str]:
    """The words of a name, leaving out anything in parentheses (a place you added yourself: "Market (Lakeview)")."""
    return [w.strip(".,;:") for w in re.sub(r"\([^)]*\)", " ", name or "").split() if w.strip(".,;:")]


def _fused(word: str, towns: Iterable[str]) -> Optional[str]:
    lw = word.lower()
    return next((t for t in towns if len(lw) > len(t) and lw.endswith(t)), None)


def weak(name: str, towns: Iterable[str] = ()) -> Optional[str]:
    """Why a name looks like the bank's raw text (a key of WHY), or None when it reads like a name."""
    s = (name or "").strip()
    words = _words(s)
    if not words:
        return None
    towns = tuple(towns)
    if _WEB.search(s):
        return "web"
    if any(w.upper() in JARGON for w in words):
        return "jargon"
    if any(len(w) >= 14 and w.isalpha() and (w[1:].islower() or w.isupper()) for w in words):
        return "joined"
    if _NUMBER.search(s) or (len(words) > 1 and _STORE_NO.fullmatch(words[-1])):
        return "number"
    if any(_fused(w, towns) for w in words[1:]) or (len(words) > 1 and words[-1].lower() in towns):
        return "town"
    if _LEGAL.search(s):
        return "legal"
    if s.isupper() and len(words) > 1 and any(len(w) >= 5 and w.isalpha() for w in words):
        return "caps"
    return None


def towns(raws: Iterable[str]) -> frozenset[str]:
    """Words (lowercase, five letters or more) found just before a state code at the end of the lines of at least
    two different merchants: the towns the bank prints after a merchant's name."""
    seen: dict[str, set[str]] = {}
    for raw in raws:
        words = re.split(r"[^A-Z0-9]+", (raw or "").upper().strip())
        words = [w for w in words if w]
        if len(words) < 3 or words[-1] not in _STATES:
            continue
        town = re.sub(r"^\d+", "", words[-2])
        if len(town) >= 5 and town.isalpha():
            seen.setdefault(town.lower(), set()).add(words[0] if words[0] not in ("APLPAY", "SQ", "TST", "SP") else words[1])
    return frozenset(t for t, firsts in seen.items() if len(firsts) >= 2)


def vocabulary(names: Iterable[str]) -> frozenset[str]:
    """Known words for `split`: the common ones, plus every word of three letters or more in these names."""
    extra = {w.lower() for n in names for w in re.findall(r"[A-Za-z]{3,}", n or "")}
    return WORDS | frozenset(extra)


def split(word: str, vocab: frozenset[str] = WORDS) -> Optional[list[str]]:
    """A run-together word as its words ("goldencanyon" -> golden canyon), only when all of it is known words of
    three letters or more; the fewest pieces win. None when it can't be split that way."""
    s = word.lower()
    if not s.isalpha() or len(s) > 48:
        return None
    best: list[Optional[list[str]]] = [None] * (len(s) + 1)
    best[0] = []
    for i in range(1, len(s) + 1):
        for j in range(max(0, i - 16), i - 2):
            if best[j] is not None and s[j:i] in vocab and (best[i] is None or len(best[j]) + 1 < len(best[i])):
                best[i] = best[j] + [s[j:i]]
    return best[-1] if best[-1] and len(best[-1]) > 1 else None


def _cap(w: str) -> str:
    return w if any(ch.isdigit() for ch in w) or (len(w) <= 3 and not re.search(r"[AEIOUY]", w.upper())) \
        else w[:1].upper() + w[1:].lower()


_TRAILING = {"to", "from", "for", "of", "and", "at", "the", "on", "via"}


def tidy(name: str, towns: Iterable[str] = (), vocab: frozenset[str] = WORDS) -> Optional[str]:
    """A cleaner version of a name that `weak` finds fault with: a web address as the words of its domain, bank
    shorthand, store numbers, a town and a company suffix taken off, words split apart where they're all known, and
    all-caps text in title case. None when nothing better comes of it."""
    s = (name or "").strip()
    towns = tuple(towns)
    if _WEB.search(s):
        host = re.sub(r"^(https?://)?(www\.)?", "", s, flags=re.I).split("/")[0]
        parts = [p for p in host.split(".") if p]
        s = " ".join(re.split(r"[-_]", parts[-2] if len(parts) > 1 else parts[0])) if parts else s
    s = _LEGAL.sub("", s).strip(" ,")
    paren = " ".join(re.findall(r"\([^)]*\)", s))
    out: list[str] = []
    for w in re.sub(r"\([^)]*\)", " ", s).split():
        bare = w.strip(".,;:")
        if bare.upper() in JARGON or (out and (_STORE_NO.fullmatch(bare) or bare.startswith("#"))):
            continue
        if out and (t := _fused(bare, towns)):
            bare = bare[:len(bare) - len(t)]
            if len(bare) < 2:
                continue
        out.append(bare)
    while len(out) > 1 and out[-1].lower() in towns:
        out.pop()
    pieces = []
    for w in out:
        parts = split(w, vocab) if len(w) >= 8 and w.isalpha() and (w[1:].islower() or w.isupper()) else None
        pieces.extend(p.capitalize() for p in parts) if parts else pieces.append(w)
    if pieces and (all(p.isupper() or not p.isalpha() for p in pieces) or all(p.islower() for p in pieces)):
        pieces = [_cap(p) for p in pieces]
    while len(pieces) > 1 and pieces[-1].lower() in _TRAILING:
        pieces.pop()
    if len(pieces) == 1 and len(pieces[0]) <= 3:
        return None  # "AQ LAKEVIEW" without its town says nothing
    better = " ".join(pieces + ([paren] if paren else [])).strip()
    return better if better and better != name.strip() else None


def alike(a: str, b: str) -> bool:
    """Two names that could be one merchant's: they share a word of three letters or more, or one's letters hold
    the other's ("Goldencanyonsaloon" and "Golden Canyon Saloon")."""
    wa, wb = ({w.lower() for w in re.findall(r"[A-Za-z]{3,}", x)} for x in (a, b))
    na, nb = norm(a), norm(b)
    return bool(wa & wb) or (min(len(na), len(nb)) >= 4 and (na in nb or nb in na))


def norm(name: str) -> str:
    """A name with case, punctuation, a leading "The" and a company suffix left out, for spotting one merchant filed
    under several spellings ("Skyline Cafe, Inc." and "Skyline cafe")."""
    s = (name or "").strip().lower()
    s = re.sub(r"^the\s+", "", s)
    while (m := _LEGAL_ANY.search(s)) and m.start() > 0:
        s = s[:m.start()]
    return re.sub(r"[^a-z0-9]+", "", s)
