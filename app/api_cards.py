"""One finish per account. Keep the original glass flag readable by older servers."""

from . import db

FINISH_CODES = {"Brushed": "0", "Liquid Glass": "1", "Foil": "foil", "Liquid Gold": "gold"}
FINISH_NAMES = {code: name for name, code in FINISH_CODES.items()}


def set_finish(con, aid: int, name: str):
    db.set_setting(con, f"card_glass:{aid}", FINISH_CODES[name])
