---
name: brief-check
description: Independently re-derive the Owner's brief for a PR from its diff and issue, compare it with the implementing agent's brief, and post the delta (missed / understated / overstated) as a PR comment. On demand, for PRs touching sign-in, access between airlines, the contract with old app versions, the boarding pass or stored data. Invoke with the PR number.
disable-model-invocation: true
---

# Brief check

`/implement-issue` ends every PR with an **Owner's brief**: the implementing agent's own
account of what it did. Self-reports are honest but predictably miss things outside what the
agent set out to do. This skill is the second opinion: write the brief again **from the diff
alone**, then show the owner where the two disagree. It is not a code review (that's the bot
on every push): the question here is "does the owner have an accurate picture?", not "is the
code correct?". Ported from flyfun-forms' `brief-check`.

Read-only on code: no edits, commits or checkouts. The only write is one PR comment.

## When it is worth running

Most PRs don't need it. Run it when the diff touches one of the high-risk areas of this repo:

- **Sign-in**: Apple identity tokens, the legacy unverified path and `LEGACY_AUTH_UNTIL`,
  airline tokens, any new way to sign in.
- **Access between airlines**: a route or lookup that could read or change another airline's
  passengers, aircraft, flights or tickets; ticket verification and signatures.
- **The contract with old app versions**: routes, JSON names, date formats, URLs that the App
  Store version still calls (`designs/ios-server-contract.md`).
- Also: the boarding pass passengers receive (Wallet pass, web page, QR code), and stored rows
  (`tables.py`, JSON shapes, deletes).

## Inputs

- `<pr-number>`: required. If missing, use the PR for the current branch; if none, ask and stop.

Locally, `gh` must run with the sandbox disabled (else it returns empty, exit 0). In the cloud
only `gh api` works: the commands below are given in that form.

## Step 1 — Gather

1. The PR and its comments: `gh api repos/roznet/flyfunboarding/pulls/<n> --jq '.body'` and
   `gh api 'repos/roznet/flyfunboarding/issues/<n>/comments?per_page=100' --jq '.[]|"--- \(.user.login):\n\(.body)"'`.
   Find the agent's **Owner's brief** (PR body or a comment). None → say so: you'll still
   write yours, and the delta section becomes "no brief to compare".
2. The linked issue(s) from `Closes #N` / `Addresses #N`, full thread. Only text by `roznet`
   or the `claude` bot defines the plan (`CLAUDE.md`). **Check the premise:** confirm which
   issue the PR actually implements before assuming.
3. The diff, all of it: `gh api repos/roznet/flyfunboarding/pulls/<n> -H 'Accept: application/vnd.github.diff'`.
   Read the base branch around it where needed to judge behaviour: callers, settings and their
   defaults (`server/app/config.py`, `docker-compose.yml`), the airline check on each route,
   what `RemoteService.swift` sends and decodes, what is stored and in which JSON shape.
4. Head-commit status: the check runs on the head
   (`gh api repos/roznet/flyfunboarding/commits/<sha>/check-runs --jq '.check_runs[]|"\(.name) \(.status) \(.conclusion)"'`)
   and any review-bot comment on the head commit (first line contains "Code Review"), noting
   which findings are unanswered.

## Step 2 — Write your own brief

Use the template and rules in `.claude/skills/implement-issue/SKILL.md` Step 6, including its
checklist of gaps. Build it from the diff, **not** by editing theirs. At most ~30 lines.

## Step 3 — The delta

At most ~12 bullets, most important first, each tagged:

- **MISSED**: a decision, failure mode, deploy step, SQL to run by hand, or departure from the
  issue that their brief doesn't mention.
- **UNDERSTATED**: mentioned, but the size or risk is bigger than they say (re-derive numbers
  yourself). For example: an old app version that breaks, not just "may need an update".
- **OVERSTATED**: a verification claim the repo can't back (CI pending on the head, the
  contract test skipped rather than passed, "compiles" with no build), or a risk smaller than
  stated. Good news counts too.
- **AGREE**: only where it's notable that they got a hard thing right.

Cite `file:line` from the diff. Be fair: if their brief is accurate, say so plainly. A short
delta is a good result.

The repo is public: if you find a security hole in what is live, don't describe it in the
comment. Say "a security point, reported to the owner directly" and tell the owner in the
session.

## Step 4 — Verdict and post

One line: anything here that should block the merge, or that must be settled before a server
deploy or an App Store release? Usually "no blocker; X before /deploy".

Post one comment (body written to a file first):

```bash
gh api repos/roznet/flyfunboarding/issues/<n>/comments -F body=@<file>
```

```
## Brief check (independent)

**Verdict:** <one line>

### Delta vs the agent's brief
- **MISSED:** …

<details><summary>Independent brief</summary>

<your brief>

</details>

---
_Generated by [Claude Code](https://claude.ai/code)_
```

The first line must not contain "Code Review" (that string is how `/process-review` finds the
review bot). Then print the verdict and delta in the terminal.
