"""Shared by the statement-parser test modules (not itself a test file) —
builds a real PDF with reportlab so parser tests exercise the actual
pdfplumber extraction path, not just the text-parsing logic.
"""

import io

from reportlab.pdfgen import canvas


def pdf_from_lines(lines: list[str]) -> bytes:
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=(612, 792))
    y = 740
    for line in lines:
        c.drawString(40, y, line)
        y -= 16
    c.save()
    return buf.getvalue()
