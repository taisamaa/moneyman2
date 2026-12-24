"""Download example statements published by banks and converter sites into backend/tests/statement_samples/pdfs/.

The PDFs are other people's documents: they stay on this machine (the folder is git-ignored) and are only ever read as
data. Usage: python scripts/fetch_statement_samples.py
"""

import sys
import time
import urllib.request
from pathlib import Path

DEST = Path(__file__).resolve().parent.parent / "tests" / "statement_samples" / "pdfs"

# example statements from financefileconverter.com/bank-statement-examples (one per bank)
FFC = """ally-bank bank-of-america bendigo-bank bmo capital-one-bank cash-app schwab chase chime cibc citi-bank
citizens-bank comerica commbank commerce-bank credit-one-bank dcu desjardins discover-bank eq-bank fifth-third-bank
first-direct found frost-bank go2bank green-dot halifax hsa-bank hsbc huntington-bank ibc-bank ing keybank lloyds
m-and-t-bank marcus merrick-bank metro-bank monzo n26 nab natwest navy-federal netspend optum-bank paypal pnc-bank
prosperity-bank rbc regions-bank revolut royal-bank-of-scotland santander-bank scotiabank simplii-financial sofi
standard-chartered starling-bank suncorp synchrony-bank synovus tangerine-bank td-bank truist-bank us-bank usaa varo
walmart-moneycard webster-bank wells-fargo-bank westpac wise woodforest-national-bank absa anz associated-bank axis-bank
bank-of-china bank-of-scotland barclays becu boq dcu deutsche-bank first-citizens nationwide""".split()

OTHER = {
    "impact_bank": "https://www.impact-bank.com/user/file/dummy_statement.pdf",
    "commerce_bank_2003": "https://www.commercebank.com/-/media/cb/pdf/personal/bank/statement_sample1.pdf",
    "chase_paperless": "https://www.chase.com/content/dam/chase-ux/documents/digital/resources/paperless_statements_chase_sample.pdf",
}


def main() -> int:
    DEST.mkdir(parents=True, exist_ok=True)
    jobs = {slug: f"https://financefileconverter.com/examples/{slug}.pdf" for slug in dict.fromkeys(FFC)}
    jobs.update(OTHER)
    got = 0
    for name, url in jobs.items():
        target = DEST / f"{name}.pdf"
        if target.exists():
            continue
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            data = urllib.request.urlopen(req, timeout=40).read()
        except Exception as e:  # noqa: BLE001
            print(f"skip {name}: {e}")
            continue
        if data[:4] != b"%PDF":
            print(f"skip {name}: not a PDF")
            continue
        target.write_bytes(data)
        got += 1
        time.sleep(0.4)
    print(f"downloaded {got} new files into {DEST}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
