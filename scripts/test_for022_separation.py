"""Regressão da leitura de Separação no FOR022, sem acesso à produção."""
import ast
import re
import unicodedata
import unittest
from datetime import date, datetime, timedelta
from io import BytesIO
from pathlib import Path

import pandas as pd

SOURCE = Path(__file__).resolve().parents[1] / "streamlit_app.py"
SELECTED = {"normalize_op", "_parse_br_schedule_date", "parse_dates", "read_macro_schedule"}
nodes = [
    node for node in ast.parse(SOURCE.read_text()).body
    if isinstance(node, ast.FunctionDef) and node.name in SELECTED
]
ns = dict(pd=pd, re=re, date=date, datetime=datetime, timedelta=timedelta,
          unicodedata=unicodedata,
          _read_excel_bytes_cached=lambda data, sheet: pd.read_excel(BytesIO(data), sheet_name=sheet))
exec(compile(ast.Module(body=nodes, type_ignores=[]), str(SOURCE), "exec"), ns)
read_macro_schedule = ns["read_macro_schedule"]


def frame(columns):
    return pd.DataFrame({"OP": ["12345678001", "12345678002"], "PSY": ["12345678", "12345678"],
                         "Cliente": ["Teste", "Teste"], "Produto": ["A", "B"], **columns})


class SeparationColumnTests(unittest.TestCase):
    def test_excel_moved_column_uses_separation_not_end_of_assembly(self):
        cols = {f"etapa {n}": [None, None] for n in range(15)}
        workbook = BytesIO()
        with pd.ExcelWriter(workbook, engine="openpyxl") as writer:
            frame({**cols, "separação": ["07/12/2026", None], "MONTAGEM_INICIO": ["08/12/2026"] * 2,
                   "MONTAGEM_FIM": ["09/12/2026"] * 2}).to_excel(writer, sheet_name="Datas esperadas", index=False)
        data, meta = read_macro_schedule(workbook)
        self.assertEqual(data.iloc[0].data_separacao, date(2026, 12, 7))
        self.assertIsNone(data.iloc[1].data_separacao)
        self.assertEqual(meta["ops_com_data"], 1)

    def test_legacy_position_and_excel_serial(self):
        cols = {f"etapa {n}": [None, None] for n in range(17)}
        excel_serial = (date(2026, 12, 7) - date(1899, 12, 30)).days
        data, _ = read_macro_schedule(frame({**cols, " DATA DE SEPARAÇÃO ": [excel_serial, "2026-12-09"]}))
        self.assertEqual(data.data_separacao.tolist(), [date(2026, 12, 7), date(2026, 12, 9)])

    def test_missing_column_never_falls_back_to_assembly(self):
        with self.assertRaisesRegex(ValueError, "única coluna"):
            read_macro_schedule(frame({"MONTAGEM_FIM": ["09/12/2026"] * 2}))

    def test_duplicate_headers_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "única coluna"):
            read_macro_schedule(frame({"Separação": ["07/12/2026"] * 2,
                                       "Separação.1": ["09/12/2026"] * 2}))


if __name__ == "__main__":
    unittest.main()
