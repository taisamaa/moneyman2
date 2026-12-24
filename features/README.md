# Features

One file per feature: `features/<feature_name>.md`. See `TEMPLATE.md` for
the required sections. This is where a feature's requirements are broken
down and tied to the test case that proves each one, so the file is both
the spec and the audit trail for what "done" meant when it shipped.

## When to add one

Any new feature developed on a `feature/<name>` branch (see
`CONTRIBUTING.md`) gets a matching `features/<name>.md`, opened in the same
PR as the implementation. Bug fixes on `bugfix/<name>` branches don't need
one unless the fix is big enough to carry new requirements of its own.

## Rules

- Break the feature down into the **simplest** requirements you can — each
  row in the table should be small enough to be tested by one test case,
  not a paragraph of bundled behavior.
- Every requirement row needs a real test: a `path/to/test_file.py::test_name`
  (backend) or `path/to/test_file.dart` (frontend) that actually exists by
  the time the PR merges — not a placeholder.
- Capture limitations as you find them during implementation/testing, not
  from memory afterward — a constraint discovered mid-feature is easy to
  forget by the time the PR is written up.

This is a documentation convention, not a CI gate — nothing currently
enforces it automatically, so it depends on PR review.
