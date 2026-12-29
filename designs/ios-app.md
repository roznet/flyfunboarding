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
  in `project.pbxproj`: `Info.plist` (it is the target's `INFOPLIST_FILE`), the `python/`
  tooling that builds `airports.db` (`Makefile`, `README.md`, `airports.py`) and
  `secrets.sample.json`. A new file that must not ship goes there, or outside the folder.
- Resources in subfolders are copied flat into the bundle, as with groups before: the code
  finds `airports.db`, `combined-shapefile.*` and `secrets.json` at the bundle root.
- **Gitignored files the build creates.** The run-script phases create `secrets.json` (from
  `secrets.sample.json`) and an empty `airports.db` when missing. A synchronized folder lists
  its files when the build starts, so in a fresh checkout they are only copied from the
  second build. `scripts/check_app_resources.py` checks they exist before building.
- The test signature fixtures (`sample_keys.json`, `sample_validate_*.json`) live in the test
  folder; `samples/test_signature.json` (gitignored) too. The app's `Preview Content` keeps
  the preview samples, which are development assets and stay out of release builds.

## CI

`ios-build.yml` compiles the app and its tests (`build-for-testing`) on every push touching
`app/`. It runs no test yet.
