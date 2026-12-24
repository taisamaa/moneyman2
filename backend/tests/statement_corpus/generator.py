"""Renders statement PDFs in the layouts real banks use, from transactions whose correct answer is known.

No real bank publishes a hundred sample statements, so the parser is measured against these instead: each `Spec` copies the
*shape* of one family of statements (where the date sits, whether money out and in are separate columns or one signed
column, whether there is a running balance, how credits are marked, what the sections are called, how the period is
printed) and every generated statement carries its own ground truth. Names are fictional; the layouts are not.
"""

import io
import random
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Callable, Dict, List, Optional, Tuple

from reportlab.pdfgen import canvas

PAGE_W, PAGE_H = 612, 792


@dataclass
class Txn:
    date: date
    amount: float  # the app's convention: negative = money out
    desc: str
    post: Optional[date] = None
    ref: str = ""
    kind: str = ""  # "", "fee", "interest", "check"


@dataclass
class Stmt:
    txns: List[Txn]
    opening: float
    closing: float
    start: date
    end: date
    hidden_interest: float = 0.0  # interest that is in the balance but only listed in the summary box


@dataclass
class Spec:
    name: str
    kind: str  # "bank" | "card"
    date_fmt: str
    cols: List[Tuple[str, float, float]]  # role, x0, x1 (money is right-aligned at x1)
    headers: List[Tuple[str, float, str]]  # text, x, align ("l"|"r"); drawn on one line unless header2 is given
    money: str = "plain"
    sectioned: bool = False
    sections: Dict[str, str] = field(default_factory=dict)  # in / out / fee / interest / check -> heading
    credit_section_neg: bool = True  # card: credits printed with a minus inside the credits section
    debit_section_neg: bool = False  # bank: withdrawals printed with a minus inside their section
    balance: str = "none"  # none | running | day
    summary: str = "bank"  # bank | card | wf
    period: Callable[[date, date], str] = lambda a, b: f"{a:%B %d, %Y} through {b:%B %d, %Y}"
    wrap_at: int = 38
    per_page: int = 34
    header2: Optional[List[Tuple[str, float, str]]] = None
    ref_col: bool = False
    desc_prefix: str = ""
    star: bool = False
    amount_on_second_line: bool = False
    hide_interest: bool = False
    check_groups: bool = False
    date_in_second_column: bool = False


_MERCHANTS = [
    "TRADER JOE S #221 AUSTIN TX", "UBER *TRIP HELP.UBER.COM CA", "SQ *BLUE BOTTLE COFFEE", "AMAZON MKTPLACE PMTS WA",
    "SHELL OIL 57443210 CHICAGO IL", "NETFLIX.COM LOS GATOS CA", "WHOLEFDS MKT #10234 AUSTIN TX", "COSTCO WHSE #0123",
    "DOORDASH*CHIPOTLE 855-973-1040 CA", "SPOTIFY USA 877-7781161 NY", "TARGET 00012345 PORTLAND OR", "CVS/PHARMACY #04512",
    "COMCAST CABLE COMM 800-266-2278", "LYFT *RIDE SUN 8AM", "APPLE.COM/BILL 866-712-7753 CA", "PANERA BREAD #204 BOSTON MA",
    "ATM WITHDRAWAL 12/05 MACH ID 0021F 2055 MAIN ST", "ZELLE PAYMENT TO J SMITH JPM99XXXXXXX", "HOME DEPOT #4411 DENVER CO",
]
_DEPOSITS = ["ACME CORP PAYROLL PPD ID: 9111111101", "ZELLE PAYMENT FROM A LEE", "MOBILE DEPOSIT", "INTEREST PAYMENT", "VENMO CASHOUT"]


def make_stmt(kind: str, seed: int, start: date, days: int = 30, n: int = 24, interest: bool = True) -> Stmt:
    rnd = random.Random(seed)
    end = start + timedelta(days=days)
    txns: List[Txn] = []
    for _ in range(n):
        d = start + timedelta(days=rnd.randint(0, days))
        roll = rnd.random()
        if kind == "bank":
            if roll < 0.22:
                amt, desc = round(rnd.uniform(40, 3200), 2), rnd.choice(_DEPOSITS)
            else:
                amt, desc = -round(rnd.choice([rnd.uniform(3, 120), rnd.uniform(120, 1800)]), 2), rnd.choice(_MERCHANTS)
        else:
            if roll < 0.12:
                amt, desc = round(rnd.uniform(20, 900), 2), rnd.choice(["PAYMENT THANK YOU", "AUTOPAY PAYMENT", "AMAZON MKTPLACE PMTS WA"])
            else:
                amt, desc = -round(rnd.choice([rnd.uniform(2, 90), rnd.uniform(90, 2400)]), 2), rnd.choice(_MERCHANTS)
        txns.append(Txn(d, amt, desc, post=d + timedelta(days=rnd.randint(0, 2)), ref=str(rnd.randint(1000, 9999))))
    # two genuinely identical rows on one day must both survive
    dup_date = start + timedelta(days=5)
    txns.append(Txn(dup_date, -28.48, "AMAZON MKTPLACE PMTS WA", post=dup_date))
    txns.append(Txn(dup_date, -28.48, "AMAZON MKTPLACE PMTS WA", post=dup_date))
    txns.sort(key=lambda t: t.date)
    hidden = 0.0
    if kind == "card" and interest:
        hidden = round(rnd.uniform(3, 40), 2)
    opening = round(rnd.uniform(1500, 6000), 2)
    net = round(sum(t.amount for t in txns), 2)
    if kind == "bank":
        closing = round(opening + net, 2)
    else:
        closing = round(opening - net + hidden, 2)
    return Stmt(txns=txns, opening=opening, closing=closing, start=start, end=end, hidden_interest=hidden)


def money(mag: float, negative: bool, style: str) -> str:
    s = f"{mag:,.2f}"
    if style == "plain":
        return ("-" if negative else "") + s
    if style == "dollar":
        return ("-" if negative else "") + "$" + s
    if style == "dollar_space":
        return ("- " if negative else "") + "$" + s
    if style == "trailing":
        return s + ("-" if negative else "")
    if style == "cr":
        return ("$" + s + " CR") if negative else "$" + s
    if style == "paren":
        return f"({s})" if negative else s
    if style == "eu":
        e = s.replace(",", "X").replace(".", ",").replace("X", ".")
        return ("-" if negative else "") + e
    raise ValueError(style)


class _Doc:
    def __init__(self, total_pages: Optional[int]):
        self.buf = io.BytesIO()
        self.c = canvas.Canvas(self.buf, pagesize=(PAGE_W, PAGE_H))
        self.y = PAGE_H - 50
        self.page = 1
        self.total = total_pages

    def text(self, x, s, size=8.5, align="l", bold=False):
        self.c.setFont("Helvetica-Bold" if bold else "Helvetica", size)
        (self.c.drawRightString if align == "r" else self.c.drawString)(x, self.y, s)

    def line(self, dy=12):
        self.y -= dy

    def ensure(self, need: int, redraw: Callable[[], None]):
        if self.y - need < 60:
            self.footer()
            self.c.showPage()
            self.page += 1
            self.y = PAGE_H - 50
            self.text(40, "Northwind Statement (continued)", 8)
            self.line(16)
            redraw()

    def footer(self):
        self.c.setFont("Helvetica", 7)
        self.c.drawString(40, 30, f"Page {self.page} of {self.total or 1}")
        self.c.drawString(300, 30, "Customer service 1-800-555-0100  www.northwindbank.example")

    def finish(self) -> bytes:
        self.footer()
        self.c.save()
        return self.buf.getvalue()


def _col(spec: Spec, role: str):
    return next((c for c in spec.cols if c[0] == role), None)


def render(spec: Spec, st: Stmt) -> bytes:
    pages = _render(spec, st, None)[1]
    return _render(spec, st, pages)[0]


def _render(spec: Spec, st: Stmt, total_pages: Optional[int]):
    doc = _Doc(total_pages)
    is_card = spec.kind == "card"
    doc.text(40, "NORTHWIND " + ("CARD SERVICES" if is_card else "BANK"), 13, bold=True)
    doc.line(16)
    doc.text(40, "JORDAN P SAMPLE   100 MAIN STREET   ANYTOWN ST 00000", 8)
    doc.line(14)
    doc.text(40, spec.period(st.start, st.end), 9)
    doc.line(16)

    # ---- summary box
    in_sum = round(sum(t.amount for t in st.txns if t.amount > 0), 2)
    out_sum = round(-sum(t.amount for t in st.txns if t.amount < 0), 2)
    doc.text(40, "Account Summary" if is_card else "Account summary", 10, bold=True)
    doc.line(13)
    rows: List[Tuple[str, str]]
    ds = "eu" if spec.money == "eu" else "dollar"
    if spec.summary == "card":
        rows = [
            ("Previous Balance", money(st.opening, False, ds)),
            ("Payment, Credits", money(in_sum, True, ds)),
            ("Purchases", "+ " + money(out_sum, False, ds)),
            ("Fees Charged", money(0, False, ds)),
            ("Interest Charged", money(st.hidden_interest, False, ds)),
            ("New Balance", money(st.closing, False, ds)),
        ]
    elif spec.summary == "wf":
        rows = [
            (f"Balance on {st.start:%m/%d}", money(st.opening, False, ds)),
            ("Deposits and interest", money(in_sum, False, "eu" if ds=="eu" else "plain")),
            ("Withdrawals", "- " + money(out_sum, False, "eu" if ds=="eu" else "plain")),
            (f"Balance on {st.end:%m/%d}", money(st.closing, False, ds)),
        ]
    else:
        rows = [
            ("Beginning Balance", money(st.opening, False, ds)),
            ("Deposits and Additions", money(in_sum, False, ds)),
            ("Withdrawals and Subtractions", money(out_sum, True, ds)),
            ("Ending Balance", money(st.closing, False, ds)),
        ]
    for label, val in rows:
        doc.text(50, label, 8.5)
        doc.text(300, val, 8.5, align="r")
        doc.line(11)
    doc.line(10)

    # ---- sections
    def fmt_date(d: date) -> str:
        out = d.strftime(spec.date_fmt)
        if spec.date_fmt.startswith("%b"):
            out = out.replace(" 0", " ")
        return out + ("*" if spec.star else "")

    if spec.sectioned:
        groups: List[Tuple[str, List[Txn]]] = []
        credits = [t for t in st.txns if t.amount > 0]
        debits = [t for t in st.txns if t.amount < 0 and t.kind not in ("check",)]
        checks = [t for t in st.txns if t.kind == "check"]
        if spec.check_groups:
            debits = [t for t in debits if t.kind != "check"]
        groups.append((spec.sections["in"], credits))
        groups.append((spec.sections["out"], debits))
        if checks:
            groups.append((spec.sections.get("check", "Checks"), checks))
    else:
        groups = [(spec.sections.get("all", "Transaction detail"), list(st.txns))]

    running = st.opening
    balances: Dict[int, float] = {}
    # running balance follows statement order (date order across all groups), computed up front
    bal = st.opening
    for t in sorted(st.txns, key=lambda t: t.date):
        bal = round(bal + t.amount, 2)
        balances[id(t)] = bal
    last_of_day = {}
    for t in sorted(st.txns, key=lambda t: t.date):
        last_of_day[t.date] = id(t)

    def header():
        for text, x, al in spec.headers:
            doc.text(x, text, 8, align=al, bold=True)
        doc.line(11)
        if spec.header2:
            for text, x, al in spec.header2:
                doc.text(x, text, 8, align=al, bold=True)
            doc.line(11)

    for title, txs in groups:
        if not txs:
            continue
        doc.ensure(60, lambda: None)
        doc.text(40, title, 10, bold=True)
        doc.line(14)
        if spec.header2:
            # two-line header: the first line sits above, so draw it first
            for text, x, al in spec.headers:
                doc.text(x, text, 8, align=al, bold=True)
            doc.line(10)
            for text, x, al in spec.header2:
                doc.text(x, text, 8, align=al, bold=True)
            doc.line(12)
        else:
            header()
        if title == spec.sections.get("check") and spec.check_groups:
            _draw_check_groups(doc, spec, txs, fmt_date)
            continue
        for t in txs:
            _draw_row(doc, spec, t, title, fmt_date, balances, last_of_day, header)
        total = round(sum(abs(t.amount) for t in txs), 2)
        doc.line(2)
        doc.text(40, f"Total {title.lower()}", 8.5, bold=True)
        doc.text(spec.cols[-1][2], money(total, False, "dollar"), 8.5, align="r")
        doc.line(18)

    if st.hidden_interest and not spec.hide_interest and is_card:
        pass
    doc.line(8)
    doc.text(40, "Important information about your account", 10, bold=True)
    doc.line(12)
    doc.text(40, "Interest Charge Calculation  Days in billing cycle: 30", 8)
    doc.line(11)
    doc.text(40, "Purchases  19.99% (v)  Balance subject to interest rate $1,234.00  Interest charge $0.00", 8)
    return doc.finish(), doc.page


def _draw_check_groups(doc: _Doc, spec: Spec, txs: List[Txn], fmt_date):
    """Two checks per printed row: Number Date Amount | Number Date Amount."""
    left = [c for c in spec.cols if c[0] in ("ref", "date", "amount")]
    # left group uses the spec's own columns; right group is shifted
    shift = 280
    for i in range(0, len(txs), 2):
        pair = txs[i:i + 2]
        for gi, t in enumerate(pair):
            off = gi * shift
            doc.c.setFont("Helvetica", 8.5)
            doc.c.drawString(40 + off, doc.y, t.ref)
            doc.c.drawString(95 + off, doc.y, t.date.strftime("%m/%d"))
            doc.c.drawRightString(250 + off, doc.y, money(abs(t.amount), False, "plain"))
        doc.line(11)
    doc.line(6)


def _draw_row(doc: _Doc, spec: Spec, t: Txn, title: str, fmt_date, balances, last_of_day, header):
    desc = (spec.desc_prefix + t.desc)
    parts = [desc]
    if len(desc) > spec.wrap_at:
        cut = desc.rfind(" ", 0, spec.wrap_at)
        cut = cut if cut > 10 else spec.wrap_at
        parts = [desc[:cut], desc[cut:].strip()]
    need = 11 * len(parts) + 4
    doc.ensure(need, lambda: header())
    is_card = spec.kind == "card"
    date_c, post_c, desc_c = _col(spec, "date"), _col(spec, "post"), _col(spec, "desc")
    amount_c, debit_c, credit_c, bal_c = _col(spec, "amount"), _col(spec, "debit"), _col(spec, "credit"), _col(spec, "balance")
    ref_c = _col(spec, "ref")
    in_credit_section = spec.sectioned and t.amount > 0
    first_y = doc.y

    c = doc.c
    c.setFont("Helvetica", 8.5)
    if date_c:
        c.drawString(date_c[1], doc.y, fmt_date(t.date))
    if post_c:
        c.drawString(post_c[1], doc.y, fmt_date(t.post or t.date))
    if desc_c:
        c.drawString(desc_c[1], doc.y, parts[0])
    if ref_c and spec.ref_col:
        c.drawString(ref_c[1], doc.y, t.ref)

    mag = abs(t.amount)
    if amount_c:
        if spec.sectioned and is_card:
            neg = in_credit_section and spec.credit_section_neg
        elif spec.sectioned:
            neg = (t.amount < 0) and spec.debit_section_neg
        else:
            neg = (t.amount > 0) if is_card else (t.amount < 0)
        y = doc.y
        if spec.amount_on_second_line and len(parts) > 1:
            y = doc.y - 11
        c.drawRightString(amount_c[2], y, money(mag, neg, spec.money))
    else:
        col = credit_c if t.amount > 0 else debit_c
        c.drawRightString(col[2], doc.y, money(mag, False, spec.money))
    skip_c = _col(spec, "skip")
    if skip_c and t.amount < 0:
        c.drawRightString(skip_c[2], doc.y, f"2% ${mag * 0.02:.2f}")
    if bal_c and spec.balance != "none":
        if spec.balance == "running" or last_of_day.get(t.date) == id(t):
            c.drawRightString(bal_c[2], doc.y, money(abs(balances[id(t)]), balances[id(t)] < 0, "plain" if spec.money != "eu" else "eu"))
    doc.line(11)
    for extra in parts[1:]:
        c.setFont("Helvetica", 8.5)
        c.drawString(desc_c[1], doc.y, extra)
        doc.line(11)
    doc.line(2)
