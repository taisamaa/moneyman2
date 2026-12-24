<!--
Pull requests go into `dev`. Only the release pull request (`dev` into `main`, titled "Release vX.Y.Z") targets `main`.
-->

## What and why


## How you checked it
<!-- Tests you ran or added, screens you opened, devices you tried. -->

## Checklist
- [ ] This pull request targets `dev`
- [ ] Backend: `cd backend && pytest tests/` passes (if you changed the backend)
- [ ] App: `cd frontend && flutter analyze --no-fatal-infos && flutter test` passes (if you changed the app)
- [ ] No secrets, `.env` files, personal data or real financial data in the change
