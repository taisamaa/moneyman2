# Contributors

These people can review pull requests into `dev`. For now only the owner can merge them.

| GitHub user | Role |
|---|---|
| @taisamaa | Owner. Merges the release pull request (`dev` into `main`) and tags releases |

## How the rules work

- **Anyone** can open an [issue](../../issues/new/choose) (bug report or feature request) and open a pull request **into `dev`** from a fork.
- A pull request into `dev` needs the owner's approval and merge, every conversation resolved, and the `pr-target` check passing.
  The branch must be named `feature/<name>`, `bugfix/<name>` or `patchfix/<name>`.
- `main` only ever receives the **release pull request**: from `dev`, titled `Release vX.Y.Z`. The check fails for anything else, and
  only the owner can merge it. Nobody pushes to `main` or `dev` directly.

## Becoming a contributor

After a few merged pull requests, ask in an issue titled "Contributor access". The owner adds you to this list in a pull request
and gives you Write access to the repository.
