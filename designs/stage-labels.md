# Stage labels

> Each open issue and PR carries one label naming what it needs from the owner, kept right
> by an Action and the skills, never by hand.

Status: ported 2026-12 (#20) from roznet/flyfun-weather. **The rules, transitions, plan mode
and gotchas are in the original, `designs/stage-labels.md` in flyfun-weather: read it.** This
note says only what differs here. A fix to the rules goes to flyfun-weather first, then the
script is copied over.

## What is here

| File | Does |
|---|---|
| `scripts/stage_labels.py` | All the logic (standard library only). Copy of flyfun-weather's `scripts/ops/stage_labels.py` |
| `scripts/test_stage_labels.py` | Its tests: `python3 -m pytest -q scripts/test_stage_labels.py` from the repo root, needs only pytest. CI: `scripts-tests.yml` |
| `.github/workflows/stage-labels.yml` | Runs `stage_labels.py event` on issue opened, issue comment, PR opened / pushed / drafted / closed |
| `.github/workflows/claude-code-review.yml`, job `stage-label` | Sets the PR `to-review` once the bot's review is posted |
| `implement-issue`, `process-review`, `land-pr` | Set `implementing` at branch time, `to-land`, `question`, `mac` and a follow-up's `to-start` |

In short: issues read `to-plan` → `to-start` → `implementing`; PRs read `working` /
`to-review` / `to-land`; flags `mac`, `question`, `blocked`. Merging closes both, so nothing is
cleared afterwards.

## Differences from the original

All in the block "Differences from the original" at the top of the script, so a later fix
copies over unchanged:

- `BRANCH_RE` also accepts `worktree-issue-<n>-…`, the Mac worktree branches.
- `MAC_PATHS` is `app/`, as in flyfun-weather: everything Xcode builds is there, and CI only
  compiles it, so every such PR gets `mac`.

Outside the script:

- The workflow skips pull requests from forks (`head.repo.full_name == github.repository`):
  their token is read-only, so the run would only fail. Issue events have no fork.
- The repo is public, so plan mode's anonymous reads work in a cloud session.
- The `to-review` step is a job of its own after the review (`needs: claude-review`), with a
  fresh checkout and no `id-token`: in weather it is the last step of the review job, where
  the model had a writable checkout just before repo code runs. Worth porting back.
- Actions are pinned by commit, with the version in a comment, and checkouts don't keep the
  token (`persist-credentials: false`).

## Gotchas

- **Don't run `sync` without `--dry-run`.** It is ported as is: it would put `to-plan` on #1
  to #4, old one-line ideas left without a stage on purpose, and recolour `question`. Use
  `status` and `sync --dry-run` to see what is off, then fix single items with `issue`, `pr`,
  `flag`.
- The review bot skips itself on a PR that changes `claude-code-review.yml` but exits success,
  so the `to-review` step still runs: such a PR reads `to-review` with no review (#20 itself).
- Workflows for issue and comment events run from `main`: they work only after the merge.
- Event text (titles, bodies, comments) never goes into a shell command: the script reads
  `GITHUB_EVENT_PATH`. The PR number is passed to the review step through `env`.
- In a cloud session `gh auth status` fails even where `gh api` works, so the script plans
  (exit 3): apply each printed `labels` list with the GitHub tools, one call at a time.
