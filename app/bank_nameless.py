"""Bank text that names nobody: Tally never files these by itself and never names one after an earlier row.

  wallet     a phone wallet's line with only a stand-in for the shop: Amex's "AplPay STORE <town> <state>"
  deposit    a bare deposit, check, withdrawal or reference number: "DEPOSIT ID NUMBER 123", "REMOTE ONLINE DEPOSIT"
  processor  only a payment processor's name: "Trustly, Inc", a wire "FROM: BNF-Trustly, Inc"
  p2p        Venmo, Zelle, Cash App or PayPal with no person or shop behind it

Plaid's own merchant name counts as a name unless it is itself a processor or a payment app. A wire or real-time
payment line ("REAL TIME PAYMENT CREDIT ... FROM: Betr/Betr Credit via Trustly REF: ...") is named by its sender
(`sender`), never by its first words, which every such line shares."""
from __future__ import annotations
import re
from typing import Optional

_WALLET = re.compile(r"^(APLPAY|APPLE ?PAY|GOOGLE ?PAY|GPAY|SAMSUNG ?PAY)\b\s*", re.I)
_WALLET_NAME = {"G": "Google Pay", "S": "Samsung Pay"}
# Words a wallet line puts where the shop's name would be.
_STANDIN = {"STORE", "SHOP", "MERCHANT", "PURCHASE", "POS", "TERMINAL", "PAYMENT", "RETAIL", "SALE"}
_STATES = set("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC "
              "ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC".split())
# Reference words that carry no name ("ID NUMBER", "REF", "CONF").
_REF = {"ID", "NUMBER", "NUM", "NO", "NBR", "REF", "REFERENCE", "CONF", "CONFIRMATION", "TRACE", "SEQ", "TRN",
        "ITEM", "SERIAL", "TRANS", "TRANSACTION", "DES", "INDN", "CO", "WEB", "PPD", "CCD"}
_DEPOSIT = {"DEPOSIT", "DEPOSITS", "EDEPOSIT", "CHECK", "CHECKS", "CHK", "DRAFT", "WITHDRAWAL", "WITHDRAW",
            "REMOTE", "ONLINE", "MOBILE", "BRANCH", "TELLER", "IMAGE", "ATM", "CASH", "COUNTER", "SHARE", "CREDIT",
            "DEBIT"}
_MOVE = {"TRANSFER", "TRANSFERS", "XFER", "XFR", "TRNSFR", "PAYMENT", "PAYMENTS", "PMT", "AUTOPAY", "EPAY"}
PROCESSORS = {"TRUSTLY": "Trustly", "STRIPE": "Stripe", "NUVEI": "Nuvei", "ADYEN": "Adyen", "WORLDPAY": "Worldpay",
              "DWOLLA": "Dwolla", "PAYONEER": "Payoneer", "BRAINTREE": "Braintree", "AUTHNET": "Authorize.net",
              "CHECKOUT": "Checkout.com", "PAYSAFE": "Paysafe", "PAYPAL": "PayPal", "SQUARE": "Square",
              "PLAID": "Plaid", "MODERN TREASURY": "Modern Treasury"}
APPS = {"VENMO": "Venmo", "ZELLE": "Zelle", "CASH APP": "Cash App", "SQUARE CASH": "Cash App", "PAYPAL": "PayPal",
        "APPLE CASH": "Apple Cash"}
_LEGAL = {"INC", "LLC", "LTD", "CORP", "CORPORATION", "CO", "COMPANY", "GMBH", "PLC", "US", "USA", "HOLDINGS",
          "HOLDING", "BNF", "INSTANT", "PAYMENTS", "CREDIT"}
_FROM = re.compile(r"\bFROM:\s*(?:BNF-)?(.+?)(?:\s+(?:REF|INFO|IID|RECD|TRN|OBI|ID):|$)", re.I)
_VIA = re.compile(r"\s+via\s+.*$", re.I)


def _words(text: str) -> list[str]:
    return [w for w in re.split(r"[^A-Z0-9&']+", (text or "").upper()) if w and not re.search(r"\d", w)]


def _only(words: list[str], allowed: set[str]) -> bool:
    return all(w in allowed for w in words)


def processor(text: str) -> Optional[str]:
    """The processor's name when `text` names nothing but a payment processor (and company words)."""
    words = [w for w in _words(text) if w not in _LEGAL and w not in _REF]
    joined = " ".join(words)
    for key, name in PROCESSORS.items():
        if joined == key or (joined.startswith(key + " ") and _only(joined[len(key) + 1:].split(), _MOVE | _DEPOSIT)):
            return name
    return None


def sender(raw: str) -> Optional[str]:
    """Who sent a wire or real-time payment, from its "FROM:" part, without the processor it came through:
    "Betr/Betr Credit via Trustly" -> "Betr", "DraftKings/DraftKings Credit via Nuvei" -> "DraftKings". None for a
    line without one, or one whose sender is only a processor ("Trustly, Inc")."""
    m = _FROM.search(raw or "")
    if not m:
        return None
    who = _VIA.sub("", m.group(1)).split("/")[0].strip(" ,.-")
    words = [w for w in re.split(r"[^A-Za-z0-9&']+", who) if w and w.upper() not in _LEGAL]
    if not words or processor(" ".join(words)) or _only([w.upper() for w in words], _DEPOSIT | _REF):
        return None
    return " ".join(words)


def _app(text: str) -> Optional[str]:
    up = f" {text.upper()} "
    return next((name for key, name in APPS.items() if f" {key} " in up or up.strip().startswith(key)), None)


_PERSON = re.compile(r"\b(?:TO|FROM)\s+([A-Za-z][A-Za-z'\-]+(?:\s+[A-Za-z][A-Za-z'\-]+)?)", re.I)
_NOT_PEOPLE = {"CHK", "CHECKING", "SAVINGS", "SAV", "ACCOUNT", "BANK", "CARD", "THE", "YOUR", "MY", "ABA", "CONTR"}


def person(raw: str) -> Optional[str]:
    """The person a Zelle/Venmo/Cash App line names ("Zelle payment from PAT LEE 4400" -> "PAT LEE"), else None."""
    m = _PERSON.search(raw or "")
    if not m or m.group(1).split()[0].upper() in _NOT_PEOPLE:
        return None
    return m.group(1)


def wallet(raw: str) -> Optional[str]:
    """"Apple Pay" for an Apple Pay line whose shop is only a stand-in ("AplPay STORE ARVADA CO"), else None."""
    m = _WALLET.match(raw or "")
    if not m:
        return None
    rest = _words(raw[m.end():])
    while rest and rest[-1] in _STATES:
        rest.pop()
    if not rest or (rest[0] in _STANDIN and len(rest) <= 3):
        tag = m.group(1).upper()[0]
        return _WALLET_NAME.get(tag, "Apple Pay")
    return None


def _named_by_plaid(r) -> bool:
    m = (r["merchant"] or "").strip()
    return bool(m) and not processor(m) and not _app(m) and not wallet(m)


def nameless(r) -> Optional[str]:
    """Why a bank row names no merchant or person (a key of NEUTRAL), or None when it does."""
    raw = r["raw"] or ""
    if _named_by_plaid(r):
        return None
    if wallet(raw):
        return "wallet"
    if _FROM.search(raw) and re.search(r"\b(REAL TIME|RTP|WIRE|FEDWIRE)\b", raw, re.I):
        return None if sender(raw) else "processor"
    app = _app(f"{raw} {r['merchant'] or ''}")
    words = [w for w in _words(raw) if w not in _REF]
    if app and app != "PayPal":
        return None if person(raw) else "p2p"
    if processor(raw) or (app == "PayPal" and _only(words, {"PAYPAL", "INST", "BANK"} | _MOVE | _DEPOSIT)):
        return "p2p" if app == "PayPal" else "processor"
    if words and _only(words, _DEPOSIT) and not set(words) & _MOVE:
        return "deposit"
    return None


def neutral(r, kind: str) -> str:
    """A name that says only what the text says: "Apple Pay purchase", "Deposit", "Trustly payment"."""
    raw = r["raw"] or ""
    if kind == "wallet":
        return f"{wallet(raw) or 'Apple Pay'} purchase"
    if kind == "processor":
        name = processor(raw) or processor((_FROM.search(raw) or [None, ""])[1] or "") or "Processor"
        return f"{name} payment"
    if kind == "p2p":
        return _app(f"{raw} {r['merchant'] or ''}") or "Payment"
    words = set(_words(raw))
    if words & {"CHECK", "CHECKS", "CHK", "DRAFT"}:
        return "Check"
    if words & {"WITHDRAWAL", "WITHDRAW", "ATM"}:
        return "Withdrawal" if r["amount"] > 0 else "Deposit"
    return "Deposit" if r["amount"] < 0 else "Withdrawal"


NEUTRAL = {"wallet": "The bank’s text names no shop, only the wallet it was paid with.",
           "deposit": "The bank only says it was a deposit, a check or a withdrawal.",
           "processor": "The bank names only the payment processor, not who paid.",
           "p2p": "The payment app’s line names no one."}
