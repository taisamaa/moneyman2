# Contributors

These people can review and merge pull requests into `dev`. The list itself lives in [`CODEOWNERS`](CODEOWNERS), the file GitHub reads
to decide whose approval counts, so there is one list and it cannot drift.

| GitHub user | Role |
|---|---|
| @taisamaa | Owner. Merges the release pull request (`dev` into `main`) and tags releases |

## How the rules work

- **Anyone** can open an [issue](../../issues/new/choose) (bug report or feature request) and open a pull request **into `dev`** from a fork.
- A pull request into `dev` needs an approval from someone in this list, every conversation resolved, and the `pr-target` check passing.
  Only people in this list (with Write access) can merge it.
- `main` only ever receives the **release pull request**: from `dev`, titled `Release vX.Y.Z`. The check fails for anything else, and
  only the owner can merge it. Nobody pushes to `main` or `dev` directly.

## Becoming a contributor

After a few merged pull requests, ask in an issue titled "Contributor access". The owner adds you to `CODEOWNERS` in a pull request
(so the change is reviewed like any other) and gives you Write access to the repository.
