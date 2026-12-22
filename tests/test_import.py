import os

import openpyxl

from app import db
from app.importer import import_workbook, verify
from tests.test_migrate_import import ROWS, workbook


def example(path):
    """An independently balanced, two-month Money sheet for offline checks."""
    workbook(path, ROWS)
    book = openpyxl.load_workbook(path)
    sheet = book["Money"]
    # Keep interest zero so each dollar is easy to trace across months.
    sheet["D110"] = sheet["D111"] = 0
    columns = "B Q R S T U V W X Y Z AA AB AC AD AE AF AG AH".split()
    for row, values in enumerate([
        [2000, 12.35, 0, 0, 0, 1987.65, 3000.50, 0, 5000, 0, 8000.50,
         1500.25, 3000, 700, 5200.25, 132.45, 0, 10000, 3068.30],
        [0, 0, 0, 500, 250, -500, 2250.50, 0, 5250, 0, 7500.50,
         1500.25, 3000, 700, 5200.25, 132.45, 0, 10000, 2568.30],
    ], 27):
        for col, value in zip(columns, values, strict=True):
            sheet[f"{col}{row}"] = value
    book.save(path)
    return str(path)


def test_import_matches_workbook_to_the_cent(tmp_path):
    path = os.environ.get("TALLY_XLSX") or example(tmp_path / "sample.xlsx")
    con = db.connect(":memory:")
    info = import_workbook(con, path)
    assert info["transactions"] > 0
    result = verify(con, path)
    assert result[0].startswith("checked"), "\n".join(result)
