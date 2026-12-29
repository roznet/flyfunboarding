# iOS app

Notes for agents working in `app/`. The 4.0 rewrite (issue #23) lands in several PRs
(project, packages, service, screens); each section below says what is true on `main` now.

## Project

- One app target `flyfunboarding` and its unit tests `flyfunboardingTests`, in
  `app/flyfunboarding.xcodeproj` (scheme `flyfunboarding`). The unreleased second app
  `flyfunairports` was removed in 4.0: it is in git history before #23 if ever needed.
- **Synchronized folders** (Xcode 16 format, `objectVersion = 77`): `app/flyfunboarding/` is the
  app's folder and `app/flyfunboardingTests/` the tests'. Every file in them is compiled or
  copied into that target. Adding, moving or deleting a file needs no `project.pbxproj` edit;
  subfolders are free to reorganise.
- **What the folder leaves out** is the exception set `Exceptions for "flyfunboarding" folder`
  in `project.pbxproj`: `Info.plist` (the target's `INFOPLIST_FILE`), the entitlements (its
  `CODE_SIGN_ENTITLEMENTS`), `secrets.sample.json`, and in `python/` the tooling and inputs that
  build `airports.db` and fetch the time zones (`Makefile`, `README.md`, `airports.py`,
  `.gitignore`, the gitignored `airports.csv` and `runways.csv`, `combined-shapefile.prj`).
  Only `python/airports.db` and the `.shp`, `.shx`, `.dbf` time zone files ship. A new file
  that must not ship goes in the set, or outside the folder.
- Resources in subfolders are expected to be copied flat into the bundle, as with groups
  before: the code finds `airports.db`, `combined-shapefile.*` and `secrets.json` at the bundle
  root. *Not yet checked on a built app (PR #29's Mac checklist).*
- **Gitignored files the build creates.** The run-script phases create `secrets.json` (from
  `secrets.sample.json`) and an empty `airports.db` when missing. A synchronized folder lists
  its files when the build starts, so in a fresh checkout they are only copied from the
  second build, and so would an archive made from one. `/release-ios` therefore checks the
  archived app itself (`scripts/check_app_resources.py --app`), not only the checkout.
- The test signature fixtures (`sample_keys.json`, `sample_validate_*.json`) live in the test
  folder; `samples/test_signature.json` (gitignored) too. The app's `Preview Content` keeps
  the preview samples, which are development assets and stay out of release builds.

## CI

`ios-build.yml` compiles the app and its tests (`build-for-testing`) on every push touching
`app/`. It runs no test yet.
