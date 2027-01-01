---
name: release-ios
description: Build a signed Xcode archive of FlyFunBoarding ready for App Store upload — runs the release pre-flight (real bundled files, production server up to date with the app), the unit and contract tests, picks the next build number from App Store Connect, bumps the version, archives, verifies, tags, writes the App Store notes and stages the version on App Store Connect. Never submits. Invoke with an optional bump type (build / patch / minor / major).
disable-model-invocation: true
---

# Release FlyFunBoarding to the App Store

Archive the **FlyFunBoarding** iOS app (project `app/flyfunboarding.xcodeproj`, scheme
`flyfunboarding`, bundle id `net.ro-z.flyfunboarding`) and stage it on App Store Connect.
Ported from connectstats' `/release-ios`.

Helper scripts (all in `scripts/`):

| Script | Does |
|---|---|
| `check_app_resources.py` | Blocks a build that would ship an empty airport database, no timezones or another server; `--app` checks a built app |
| `bump_version.py` | Reads / sets the version of the **flyfunboarding target only** |
| `asc.py` | App Store Connect API: `status`, `latest-build`, `stage` (never submits); `submit` only when the user asks for it |

`asc.py` runs in the server's venv: `source server/venv/bin/activate`.

## Arguments

`/release-ios [build|patch|minor|major]` — default: see Step 1.

- **build** — new build number only, same `MARKETING_VERSION` (a re-upload / TestFlight build)
- **patch** — 3.1 → 3.1.1, 3.1.1 → 3.1.2
- **minor** — 3.1 → 3.2, 3.1.1 → 3.2
- **major** — 3.1 → 4.0

**`rehearsal`** (or "dry run"): run Steps 1, 2, 4 and 5 for real, but skip the bump commit
and archive to `$CLAUDE_JOB_DIR/tmp/flyfunboarding-rehearsal.xcarchive` instead of
`~/Library/Developer/Xcode/Archives/`, so it never shows in Organizer. Draft the Step 6 notes
without saving them. Nothing is committed, tagged, pushed or uploaded; run `asc.py` read-only
(`status`, `latest-build`).

## Where to run it

Prefer the **main checkout** (`~/Developer/public/flyfunboarding`) on `main`: the files the app
bundles from outside git are there (`CLAUDE.md`, "Files that aren't in git"), and so are `.env`
and the venv.

## Step 1 — Read current version

```bash
python3 scripts/bump_version.py
source server/venv/bin/activate && python3 scripts/asc.py status
```

- **The project's version isn't on App Store Connect yet** (3.1 was raised in a PR of its own,
  #16, before any upload): no bump is needed. Say so, and keep it.
- **Otherwise** ask, if not given: "Current version: X.Y (build N). Bump type?"
- A version already `WAITING_FOR_REVIEW` / `IN_REVIEW`: Step 8 will refuse to touch it, and
  cancelling a submission is the user's call. Say so now.

## Step 2 — Pre-flight checks

Report all of these as a checklist before going on. **Stop** on any marked blocking.

### 2-0 — Sync with origin and pin the commit (blocking)

```bash
git fetch -q origin
git status -sb | head -1        # must not say [behind N]
git rev-parse HEAD origin/main  # should match
git rev-parse HEAD | tee "$CLAUDE_JOB_DIR/tmp/pinned_sha"
```

Shell variables don't survive from one command to the next, so the commits are kept in files.

- **Behind** `origin/main`: stop; offer `git pull --ff-only`.
- **Ahead**: unpushed commits will ship. Say so and ask whether to push first.
- Not on `main`: warn, ask whether this is intended.

Tell the user not to pull or switch branches in this checkout until Step 7.

### 2a — Bundled files (blocking)

```bash
python3 scripts/check_app_resources.py
```

A missing `airports.db` or `secrets.json` doesn't fail the build: build phases create an empty
or a sample one.

### 2b — The server is ready for this app (blocking)

```bash
ssh brice@flyfun.aero 'cd ~/flyfunboarding && git rev-parse HEAD'
git log --oneline <that sha>..HEAD -- server images
curl -s https://boarding.flyfun.aero/api/v1/status
```

Undeployed server commits that the new app depends on → stop: `/deploy` first. App Review tests
against production.

### 2c — Info.plist and privacy

Build settings generate most of the Info.plist, so the real check is on the archive (Step 5).
Here, warn, and propose an edit, if since the last release:

- **new data leaves the device** (new fields in `RemoteService` calls, a new package that talks
  to a server) → `app/appstore/privacy.md` and the App Privacy label in App Store Connect;
- **a new permission** is asked for → a clear usage description.

Both also go in the **privacy manifest**, `app/flyfunboarding/PrivacyInfo.xcprivacy`, which must
agree with `privacy.md` and the label. It covers the packages too: a package update that starts
using another required-reason API (file dates, boot time, disk space...) needs a new entry, or
Apple mails ITMS-91053 after the upload.

### 2d — Packages (blocking)

```bash
grep -n '/Users/\|XCLocalSwiftPackageReference' app/flyfunboarding.xcodeproj/project.pbxproj || echo "no local package overrides"
P=app/flyfunboarding.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
git ls-files --error-unmatch $P && git diff --stat HEAD -- $P
```

Most packages follow a branch (`main` / `master`), so `Package.resolved` is the only thing that
fixes their version: it must be committed and unmodified. Local paths go back to the remote ones.

### 2e — Uncommitted changes (blocking unless explained)

`git status --porcelain` must show no tracked changes. Untracked files outside `app/` are fine.

### 2f — Debug leftovers (warn only)

```bash
git diff {previous}..HEAD -- app/flyfunboarding/Source | grep -E '^\+.*(print\(|NSLog\(|TODO|FIXME)' | head -20
```

`{previous}` is found in Step 6.

### 2g — Tests (blocking)

```bash
R="$CLAUDE_JOB_DIR/tmp/release-tests.xcresult"; rm -rf "$R"
xcodebuild test -project app/flyfunboarding.xcodeproj -scheme flyfunboarding \
  -destination 'platform=iOS Simulator,name=iPhone 17' -resultBundlePath "$R" \
  > "$CLAUDE_JOB_DIR/tmp/release-tests.log" 2>&1; echo rc=$?
grep -E 'error:|failed \(' "$CLAUDE_JOB_DIR/tmp/release-tests.log" | tail -25
xcrun xcresulttool get test-results summary --path "$R" | grep -E '(passed|failed|skipped)Tests'
```

Run it with `run_in_background: true`: a cold build takes a few minutes. Expect at least 7
passed and 1 skipped (2026-12-28); a run of zero tests also says `TEST SUCCEEDED`. Run them
**signed**: they use the keychain. Pick another simulator from
`xcrun simctl list devices available` if that name is gone.

The skipped one is the **contract test**, the only one that calls a server. Run it too, with a
local server at the commit that production runs (`designs/ios-server-contract.md`, last
section). It needs `flyfun_base_url_simulator` changed in `secrets.json`: do it in a worktree,
or put the file back before archiving. It must pass, not be skipped.

There are no UI tests for this app. Ask the user whether this version was tried on a real iPhone
against production: sign in, issue a pass, add it to Wallet, scan it.

## Step 3 — Pick the build number and bump

Build numbers only have to be unique **within a marketing version**, and restart for each
version (3.0 and 2.3 both shipped as build 1):

```bash
source server/venv/bin/activate && python3 scripts/asc.py latest-build --version {X.Y}
```

- **New marketing version**: normally `NEXT_BUILD=1`.
- **Build-only bump**: the version's highest uploaded build + 1. If the project's build is
  already higher (archived but never uploaded), use project + 1.

If `asc.py` is unavailable (see "One-time setup"): 1 for a new version; otherwise ask the user
for the last build shown in App Store Connect → TestFlight. A duplicate is rejected at upload,
so the fix is to re-run with a higher number.

If the project already has the right version and build, there is nothing to commit. Otherwise:

```bash
[ "$(git rev-parse HEAD)" = "$(cat "$CLAUDE_JOB_DIR/tmp/pinned_sha")" ] || echo "HEAD MOVED since pre-flight — stop"
python3 scripts/bump_version.py --build {NEXT_BUILD} [--marketing {X.Y}]
git add app/flyfunboarding.xcodeproj/project.pbxproj
git commit -m "Bump version to {X.Y} (build {N}) for App Store release"
```

If the notes (Step 6) are already approved, commit them now, before archiving. Then pin what is
being archived:

```bash
git rev-parse HEAD | tee "$CLAUDE_JOB_DIR/tmp/release_sha"
git log --oneline "$(cat "$CLAUDE_JOB_DIR/tmp/pinned_sha")..HEAD"   # nothing but the bump and the notes
```

Commit **before** archiving so the archive corresponds to a real commit. If HEAD moved, stop,
show the commits since the pinned one, and re-run the pre-flight.

## Step 4 — Clean and archive

Don't run this while a test run is still building: both use the same DerivedData and fight
over its build database.

```bash
LOG="$CLAUDE_JOB_DIR/tmp/archive.log"
xcodebuild clean -project app/flyfunboarding.xcodeproj -scheme flyfunboarding -configuration Release > /dev/null

ARCHIVE_PATH=~/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)/"flyfunboarding $(date +%d-%m-%Y,\ %H.%M).xcarchive"
xcodebuild archive \
  -project app/flyfunboarding.xcodeproj \
  -scheme flyfunboarding \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  > "$LOG" 2>&1; echo rc=$?
tail -3 "$LOG"; grep -E 'error:' "$LOG" | sort -u | head -20
echo "$ARCHIVE_PATH" | tee "$CLAUDE_JOB_DIR/tmp/archive_path"
```

Keep the full log in a file: `| tail -20` loses the first error when a build fails. Signing is
automatic (team `M7QSSF3624`); `-allowProvisioningUpdates` lets Xcode fetch profiles
on a new Mac. The path under `Archives/` makes it show up in Organizer. Timeout 600000 ms, run
in the background.

## Step 5 — Verify the archive (blocking)

```bash
ARCHIVE_PATH=$(cat "$CLAUDE_JOB_DIR/tmp/archive_path")
APP="$ARCHIVE_PATH/Products/Applications/flyfunboarding.app"
plutil -p "$ARCHIVE_PATH/Info.plist" | grep -E 'CFBundle(ShortVersionString|Version|Identifier)'
git status --porcelain -- app
[ "$(git rev-parse HEAD)" = "$(cat "$CLAUDE_JOB_DIR/tmp/release_sha")" ] && echo "HEAD is the archived commit"
python3 scripts/check_app_resources.py --app "$APP"
plutil -lint "$APP/PrivacyInfo.xcprivacy"
plutil -p "$APP/Info.plist" | grep -E 'ITSApp|UsageDescription'
ls "$ARCHIVE_PATH/dSYMs/" | grep flyfunboarding.app
codesign -d --entitlements - "$APP" 2>/dev/null | grep applesignin
```

- Version, build and `net.ro-z.flyfunboarding` match Step 3; the tree is clean; HEAD is the
  commit pinned in Step 3. Otherwise delete the archive and start over from the pre-flight.
- `check_app_resources.py` is the real proof for 2a: it checks what will ship.
- `ITSAppUsesNonExemptEncryption` is false (without it every build stops at "Missing
  Compliance"), with usage descriptions for camera, contacts and location.
- The Sign in with Apple entitlement is there: without it nobody can sign in.

The signing identity in the archive is **Apple Development**, which is expected: the upload in
Step 8 re-signs it for distribution.

## Step 6 — Release notes

Draft these while the Step 2 tests run, so the approval doesn't hold up the release. Don't
commit anything until the tests are done and the bump is committed.

Tags are the plain marketing version (`1.2`), but 2.0 to 3.0 have none. Find `{previous}`:

```bash
git tag -l '[0-9]*' --sort=-version:refname | head -3
git log --format='%h %ad %s' --date=short -S'MARKETING_VERSION = {last App Store version}' -- app/flyfunboarding.xcodeproj/project.pbxproj | tail -1   # when there is no tag (3.0: eb903ea)
git log {previous}..HEAD --oneline --no-merges -- app
```

If `release-notes/ios-{X.Y}.txt` already exists (3.1), show it, compare it with the commits
since, and ask whether it still stands. Otherwise write user-facing "What's New": 3–8
plain-language bullets, leaving out refactors, CI, docs and server work that users don't
notice. Show the notes and **wait for approval**, then save them verbatim to
`release-notes/ios-{X.Y}.txt` (plain text, `- ` bullets, no title: the whole file goes on the
store page) and commit: `Release notes for iOS {X.Y}`.

The store listing is only in English (`en-US`, 2026-12), though the app is also in French. If a
locale is added, `asc.py` picks up `ios-{X.Y}.<locale>.txt` next to the main file; other locales
get the main text.

If the version changes what `app/appstore/description.md` or `privacy.md` say, update the file
and remind the user: `asc.py` doesn't upload those two, they are pasted in App Store Connect.

## Step 7 — Tag (ask before pushing)

Confirm HEAD is still the release commit (`git log --oneline -3`).

- New marketing version: `git tag {X.Y}`
- Build-only bump (tag exists): `git tag -f {X.Y}` — moves it to the build actually shipped

Ask before `git push origin main` and `git push origin {X.Y}` (add `--force` for a moved tag).

## Step 8 — Stage on App Store Connect

Skip to the manual route in Step 9 if `asc.py` isn't set up.

```bash
source server/venv/bin/activate
python3 scripts/asc.py status
python3 scripts/asc.py stage \
  --version {X.Y} --build {N} \
  --archive "$(cat "$CLAUDE_JOB_DIR/tmp/archive_path")" \
  --notes-file release-notes/ios-{X.Y}.txt
```

Offer `--dry-run` first. For a brand-new version (the usual case) the dry run can't create
the version, so it skips What's New and just prints the text it would write. Behaviour (all
normal):

- **No submit.** `stage` and this skill never submit for review. The user presses Submit
  for Review in the web UI, or asks for it in their own words for that version; only then
  run `asc.py submit --version {X.Y} --build {N}` (`--dry-run` first). It refuses unless
  the version, the attached build and What's New all match. Approving the notes, the
  staging or a push is not asking to submit. Don't offer to run it automatically.
- **Re-runnable.** Reuses / renames the editable version, overwrites What's New.
- **Auto-release on approval** (`AFTER_APPROVAL`); pass `--release-type MANUAL` only if asked.
- **Processing wait** 5–30 min after upload; if it times out run
  `python3 scripts/asc.py wait-build --version X.Y --build N` — do not re-upload.
- **Refuses** a version already `WAITING_FOR_REVIEW` / `IN_REVIEW`; cancelling is the user's call.

Screenshots are inherited from the previous version. If screens changed visibly, say so: the
user takes new ones by hand.

Leave the App Review notes alone unless the user asks (`--review-notes "…"`). There is no demo
account: reviewers use Sign in with Apple with their own.

## Step 9 — Report

- Pre-flight checklist (with any WARNs the user accepted)
- Test results (counts), contract test included, and whether it was tried on an iPhone
- Archive path, version, build
- Tag created / moved, and whether commits and tag were pushed
- The approved release notes
- If staged: final `asc.py status`; remind them to press **Submit for Review**, or to ask for
  `asc.py submit`
- If not staged: Xcode → Window → Organizer → Distribute App → App Store Connect, then paste the
  notes in by hand
- **After the release:** what was waiting for it. Update the memory notes. For 3.1:
  `LEGACY_AUTH_UNTIL`, about 60 days after release (`designs/deployment.md`, "Ending legacy
  sign-in")

## One-time setup (asc.py)

```bash
cp scripts/env.sample .env   # at the repo root; fill in ASC_KEY_ID / ASC_ISSUER_ID
```

The App Store Connect API key is team-wide: the values in connectstats' `.env` work here
unchanged (leave `ASC_APP_ID` empty). The `.p8` is read from
`~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`. The packages `asc.py` needs (PyJWT,
requests, python-dotenv) are in `server/venv`; if one is missing after the venv is rebuilt, ask
before `pip install requests`. `.env` and `*.p8` are gitignored.
