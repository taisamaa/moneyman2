"""A statement that does not add up to its own balances must never be imported silently."""

from dataclasses import replace
from datetime import date

import pytest
from fastapi import HTTPException

from ledger_helpers import ledger_of
from models.account import AccountModel
from models.transaction import TransactionModel
from services import expense_import_service as svc
from tests.statement_corpus.generator import make_stmt, render
from tests.statement_corpus.specs import SPECS


def _card(db, test_user_id):
    acct = AccountModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Test Card", type="Credit Card", balance=0.0, is_liability=True)
    db.add(acct)
    db.commit()
    db.refresh(acct)
    return acct


def _checking(db, test_user_id):
    acct = AccountModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Test Checking", type="Checking", balance=0.0)
    db.add(acct)
    db.commit()
    db.refresh(acct)
    return acct


def _pdf(drop_one: bool):
    spec = SPECS["monthname_card"]
    st = make_stmt("card", 7, date(2026, 6, 3))
    if drop_one:
        # the statement still states the balances of the full list, but one row is missing from the page
        st = replace(st, txns=st.txns[:-1] if st.txns[-1].amount < 0 else st.txns[1:])
    return render(spec, st)


def test_a_statement_that_adds_up_reports_high_confidence(db, test_user_id, test_scope):
    acct = _card(db, test_user_id)
    out = svc.import_expenses(db, acct.id, "s.pdf", _pdf(False), apply=False, scope=test_scope)
    assert out["confidence"] == "high"
    assert out["needs_review"] is False
    assert out["reconciliation"]["status"] == "ok"
    assert out["period_start"] and out["period_end"]


def test_a_statement_with_a_missing_row_is_flagged_and_not_applied(db, test_user_id, test_scope):
    acct = _card(db, test_user_id)
    preview = svc.import_expenses(db, acct.id, "s.pdf", _pdf(True), apply=False, scope=test_scope)
    assert preview["needs_review"] is True
    assert preview["confidence"] == "low"
    assert abs(preview["reconciliation"]["difference"]) > 0.01
    assert any("add up" in w for w in preview["warnings"])

    with pytest.raises(HTTPException) as exc:
        svc.import_expenses(db, acct.id, "s.pdf", _pdf(True), apply=True, scope=test_scope)
    assert exc.value.status_code == 409
    assert db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).count() == 0


def test_the_person_can_import_an_unverified_statement_on_purpose(db, test_user_id, test_scope):
    acct = _card(db, test_user_id)
    out = svc.import_expenses(db, acct.id, "s.pdf", _pdf(True), apply=True, accept_unverified=True, scope=test_scope)
    assert out["applied"] is True
    assert db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).count() > 0


def test_the_posted_date_is_kept_when_the_statement_prints_two_dates(db, test_user_id, test_scope):
    acct = _card(db, test_user_id)
    svc.import_expenses(db, acct.id, "s.pdf", _pdf(False), apply=True, scope=test_scope)
    rows = db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).all()
    assert rows and any(r.posted_date is not None and r.posted_date >= r.date for r in rows)


def _combined_pdf():
    from pdf_helpers import pdf_from_lines

    return pdf_from_lines(
        [
            "Your Primary Checking",
            "Account number: 1111 2222 3333",
            "Beginning balance on June 1, 2026 $1,000.00",
            "Ending balance on June 30, 2026 $1,600.00",
            "Date Description Amount",
            "06/05/26 PAYROLL DEPOSIT 1,000.00",
            "06/10/26 GROCERY STORE -400.00",
            "Your Savings Account",
            "Account number: 4444 5555 6666",
            "Beginning balance on June 1, 2026 $5,000.00",
            "Ending balance on June 30, 2026 $5,050.00",
            "Date Description Amount",
            "06/15/26 TRANSFER FROM CHECKING 100.00",
            "06/20/26 MONTHLY FEE -50.00",
        ]
    )


def test_a_combined_statement_asks_which_account_and_checks_each_on_its_own(db, test_user_id, test_scope):
    acct = _checking(db, test_user_id)
    preview = svc.import_expenses(db, acct.id, "s.pdf", _combined_pdf(), apply=False, scope=test_scope)
    assert preview["needs_section"] is True
    assert [s["balance_check"] for s in preview["sections"]] == ["ok", "ok"]
    assert "3333" in preview["sections"][0]["label"] and "6666" in preview["sections"][1]["label"]
    with pytest.raises(HTTPException) as exc:
        svc.import_expenses(db, acct.id, "s.pdf", _combined_pdf(), apply=True, scope=test_scope)
    assert exc.value.status_code == 409


def test_choosing_one_account_of_a_combined_statement_reads_only_that_account(db, test_user_id, test_scope):
    acct = _checking(db, test_user_id)
    out = svc.import_expenses(db, acct.id, "s.pdf", _combined_pdf(), apply=False, section=1, scope=test_scope)
    assert out["needs_section"] is False
    assert out["reconciliation"]["status"] == "ok"
    assert sorted(t["amount"] for t in out["transactions"]) == [-50.0, 100.0]
