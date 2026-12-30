---
name: land-pr
description: Land a PR the user has judged ready — check CI and every review-bot round, test the server and the app locally (CI doesn't run the app's tests), merge with rebase, finish remaining findings directly on main, tidy up, and end with a short landing summary. Runs on the Mac; in the cloud it doesn't land app changes. Invoke with the PR number. Never deploys or releases.
disable-model-invocation: true
---

# Land PR

The user runs this once they have **decided** the PR lands. It is the last step before
shipping (`CLAUDE.md`, "Development cycle"). Everything still open — review findings,
follow-ups, polish — is finished with direct commits on `main` after the merge, not another
PR round. Ported from connectstats' `land-pr`.

`gh` must run with the sandbox disabled, otherwise it returns empty with exit 0. Run heavy
jobs (xcodebuild) one at a time.

**Cloud gate.** If `CLAUDE_CODE_REMOTE=true`, or there is no `xcodebuild`, the app can't be
built or tested. Land only a PR that touches nothing under `app/`, and a server change only
with `Server tests` green on its head commit. Otherwise stop before merging, with no push,
comment or relabel, and say in two lines that `/land-pr <n>` on the Mac finishes it.

**Only two things pause before the merge:**
1. Code that **doesn't build or whose tests fail** (Step 2).
2. Something that **can't be fixed after the merge**: a finding that would lose or corrupt
   users' data, a security hole (the repo is public: once merged, it is readable), a secret
   or real user data in the diff, or a close keyword that would wrongly close an outside
   reporter's issue.

When you pause, don't run `/process-review` yourself: flag the PR
(`python3 scripts/stage_labels.py flag <n> question`), report what you found, offer the
options (fix on the branch, land anyway and fix on main, send it back through
`/process-review`) with your recommendation, and let the user decide.

## Input

`<pr-number>` — required; if missing use the PR for the current branch, else ask and stop.

## Step 1 — Pre-merge checks

1. **State:** open, not draft (if draft, say so and offer `gh pr ready`), not conflicting:
   `gh pr view <n> --json state,isDraft,mergeStateStatus,headRefOid,body,commits,files`
2. **CI on the head commit:** `gh pr checks <n>`. The workflows only run for the paths they
   cover, so none may be there. Pending → carry on, and see "CI still running" below. A failure of
   the PR's own code → pause.
3. **Review bot:** read **every** comment by `claude` whose first line contains
   "Code Review", not just the last. No review on the head commit → note it and carry on.
4. **Triage every open finding** into "fix on main", "propose an issue (needs design)" or
   "skip (why)". Pause only for the narrow cases above.
5. **Close keywords:** for each linked issue check the author
   (`gh issue view <N> --json author`). The user's own issues → `Closes #N` is fine. An
   **outside reporter's** issue must only be `Addresses #N` in the PR body and every commit
   body (`git log origin/main..<head> --format=%B | grep -inE "close[sd]?|fixe?s?|resolve[sd]?"`);
   a stray close keyword → pause.

### CI still running: don't wait for what a local run proves

Do the checks above first, and start Step 2 without waiting for CI. **iOS build** (a compile only,
and only on `claude/**` branches, so other branches have no such check; waiting for a macOS runner can take longer
than the build) is covered by Step 2's app unit tests, **Server tests** by the server's suite with nothing skipped
that CI runs, **Scripts tests** by `python3 -m pytest -q scripts/test_stage_labels.py`. In the cloud the gate above still wants `Server tests` green.

**A local pass counts** when all of these hold:
- **Same code:** it ran on a clean tree with the content of the PR's head commit (`git rev-parse <sha>^{tree}` gives
  the same hash), or on that head rebased on `origin/main`. If `origin/main` has since gained commits
  that touch the code under test, rebase in the throwaway worktree and run it again.
- **Same tests:** it covers everything the pending job runs. The workflow file is the list, not memory.
- **Seen result:** a test count and no failures, from this session, `jobq status`, or the PR's brief or handoff by `roznet`
  that names the commit. A bare exit code or "tests pass" isn't enough.

**Then merge at once, without asking:** the user decided this on 2026-12-30. Whichever passes first counts, the local
run or CI. Never call the pending job green: the summary says "local, CI still running".
Still wait for a job with no local equivalent, and for the review bot (about a minute). A check that has **failed** is never
skipped this way, whatever passed locally: look at why first.
**After the merge,** the same workflow runs again on `main`. Watch it in the background and don't hold the summary for it:
speak up only if it fails.

## Step 2 — Local verification

Skip it for a PR that touches only docs, skills, commands or workflows.

1. Check the head out in a throwaway worktree (`git worktree add --detach .claude/worktrees/land-<n> <head-sha>`)
   and copy the files listed in `.worktreeinclude` into it; never switch the main checkout.
2. By what the diff touches (commands in `CLAUDE.md`, "Build and test"):
   - `server/`, `images/` → the server's suite. Green `Server tests` on the head commit also
     counts. Skipped tests → find out why.
   - `app/` → the unit tests, signed, on a concrete simulator, counts read from the
     `.xcresult`.
   - Routes, schemas, models or `RemoteService.swift` → the contract test
     (`designs/ios-server-contract.md`, last section), which must pass, not be skipped.
3. **The App Store version against this server:** if the PR changes a route or its JSON, say
   whether the released app still works with it. If it doesn't → pause.
4. List the specific screens, pages or passes the user should look at — only the ones this
   diff could affect.
5. A failing build or test → pause, with the error excerpt and which test.
6. Remove the throwaway worktree when done.

## Step 3 — Merge

`gh pr merge <n> --rebase --delete-branch` (fall back to `--merge` if the rebase doesn't
apply, and say so). Confirm linked issues closed, or deliberately didn't for `Addresses`.

## Step 4 — Finish it on main

- Work from a **clean** checkout of `main` synced to `origin/main`; if the main checkout
  has someone else's uncommitted changes, don't touch it — use a fresh worktree.
- Apply **all** "fix on main" findings. Anything that genuinely needs design is
  **proposed** as an issue (root cause, call sites, acceptance criteria) — never filed
  without the user's approval in this session. Create an approved one already staged:
  with the `to-start` label if another agent could implement it from the body alone
  (`gh api repos/roznet/flyfunboarding/issues -f title='…' -F body=@<file> -f 'labels[]=to-start'`),
  otherwise without one, and the Action gives it `to-plan` (`designs/stage-labels.md`).
- Build and test what you touched before pushing.
- One commit, `Follow-up to #<pr>: …`, specific paths only, attribution trailer. Push.

## Step 5 — Bookkeeping

- **Memory:** grep the memory dir for the PR/issue numbers; update notes that still call
  this work pending, or delete them if now only history.
- **Design docs:** if the PR or your follow-up changed documented behaviour and `designs/`
  wasn't updated, update the affected doc in the follow-up commit (`/sync-designs <doc>`,
  scoped — never a full sync).
- Remove the PR's local worktree if it's clean and merged; leave a dirty one and say so.

## Step 6 — Landing summary (≤ ~12 lines)

```
## Landed #<pr> — <title>   (closes #N)

**What it does:** <one line, user terms>
**For the user:** <visible change, for the pilot or the passenger, or "nothing visible">
**Fixed on main after merge:** <sha — what; or "none">
**Verified:** CI <green on sha | still running at the merge | didn't run> · server <N passed> · app <N passed> · contract <passed | n/a>
**Your check:** <screens / page / Wallet pass on the iPhone, or "none needed">
**Deploy:** <needs /deploy? with SQL or a .env change first? — or "no server change">
**Release:** <worth a /release-ios? after the deploy? one-line What's New wording — or "nothing to ship">
**Left open / proposed issues (not filed):** <items, or "none">
```

Never deploy, archive, tag or upload — `/deploy` and `/release-ios` are the user's separate steps.
