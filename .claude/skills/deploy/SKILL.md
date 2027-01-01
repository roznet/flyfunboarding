---
name: deploy
description: Deploy the Fly Fun Boarding server to production on boarding.flyfun.aero (Docker droplet) — read-only pre-flight, a confirmation gate, build and switch with a rollback image, then checks that the new code is what answers.
disable-model-invocation: true
---

# Deploy the server to production

Adapted from connectstats_server's `deploy`. Background: `designs/deployment.md`.

Production: `brice@flyfun.aero`, checkout `~/flyfunboarding` on `main`, one container
`flyfunboarding-api` (compose project in `server/`). MySQL (`shared-mysql`) and Caddy are
shared with the other sites on that droplet and are **not** part of this deploy: never
restart them from here.

What this deploys is **`server/`, `images/` and `PRIVACY.md` from `origin/main`**, never the local tree.
`server/app`, `static/`, `templates/` and `PRIVACY.md` (the page `/privacy`) are baked into the image;
`images/`, `certs/` and `keys/` are mounted, so a `git pull` alone changes `images/` live.
`server/.env` and `.env.secrets` are not in this repo (sops config repo): a change there is a
separate step, named in the report.

Each Bash call is a fresh zsh: carry `SERVER_SHA`, `TARGET_SHA` and `SINCE` as literal values.

## Pre-flight (read-only)

```bash
git fetch -q origin && git rev-parse origin/main          # TARGET_SHA
ssh brice@flyfun.aero 'cd ~/flyfunboarding && git rev-parse HEAD && git status -sb && df -h / | tail -1 && docker ps --filter name=flyfunboarding-api --format "{{.Status}}" && openssl x509 -in certs/certificate.pem -noout -enddate && sed -n "s/^\([A-Z_]*\)=.*/\1/p" server/.env server/.env.secrets | sort'
git log --oneline SERVER_SHA..TARGET_SHA -- server images PRIVACY.md
git diff --stat SERVER_SHA..TARGET_SHA -- server images PRIVACY.md
```

The last command on the server prints the **names** of the settings. Never print values.

Then read the range yourself, other sessions' commits included
(`git log -p SERVER_SHA..TARGET_SHA -- server images PRIVACY.md`), and the release notes in the PRs it lands.

- **Nothing in `server/`, `images/` or `PRIVACY.md`**, or only tests and docs → say there is nothing to
  deploy and stop.
- **Server checkout** not on `main`, dirty, or at a commit that isn't an ancestor of
  `TARGET_SHA` (`git merge-base --is-ancestor`) → someone changed production by hand or
  rolled it back: stop and ask. Local commits not on `origin/main` don't deploy: say so.
- **`tables.py` changed** → no migrations: only `AirlineTokens` is created at startup. The PR
  must give the SQL. Quote it in the report, with whether it runs before or after the switch, and
  back up first (see "Schema change"). No SQL in the PR → stop.
- **`config.py`, `docker-compose.yml` or a `.env` sample changed** → is each new setting on the
  server? If not, is the default right for production? Otherwise config first.
- **`Dockerfile` or `pyproject.toml` changed** → say what. The build always installs the
  newest versions within the bounds, so even a rebuild of the same code can change dependencies.
- **Routes or JSON changed** → does the App Store version still work with it? Check against
  its commit (`git log -S'MARKETING_VERSION = X.Y'` on the project file). If not → stop.
- **`LEGACY_AUTH_UNTIL`** has a procedure of its own (`deployment.md`, "Ending legacy sign-in").
- **Disk** ≥ 85 % → offer to remove old images first, ask (see "Rollback images").
- **Pass certificate** expires in less than 45 days → put it in the report (`deployment.md`,
  "Renewing the Pass Type ID Certificate").

## Tests

Test **the tree that deploys**. Enough: `Server tests` green on exactly `TARGET_SHA`
(`gh run list --commit TARGET_SHA`), or on the last commit of the range that touches
`server/`, `images/` or `PRIVACY.md`. Otherwise, in a detached worktree at `TARGET_SHA` with `server/.env` and
`.env.secrets` copied in, run the suite (`CLAUDE.md`, "Build and test"), then remove the worktree.

Any failure **stops the deploy**. New behaviour without a test → say so in the report.

## Confirmation gate (HARD STOP)

1. **Confirmation is its own turn.** Post the report: commits (flagging other sessions'),
   what changes, every warning above, SQL and config steps, test results. Ask for a yes,
   then **end the turn**. No deploy command in the same message, not in parallel, not after.
2. **Only an actual, readable "yes" in a later message counts.** A cancelled question, an empty
   result, a tool error or an assumption is not a yes.
3. **If tool output is unreliable, abort.** Blank, lagging or inconsistent results → stop, say
   the state can't be verified, and re-check production with one clean command. Never narrate a
   step whose result you didn't see.

## Deploy

One command per tool call, read each result before the next.

1. Keep the running image for a rollback, then pull:
   ```bash
   date -u +%Y-%m-%dT%H:%M:%SZ   # SINCE
   ssh brice@flyfun.aero 'cd ~/flyfunboarding && docker tag "$(docker inspect -f "{{.Image}}" flyfunboarding-api)" server-flyfunboarding-api:pre-TARGET_SHORT && git pull -q --ff-only && git rev-parse HEAD'
   ```
   Must print `TARGET_SHA`. Newer (someone landed a PR meanwhile) → that was not tested or
   confirmed: stop and go back to the pre-flight.
2. Build. The old container keeps running, so a failure here changes nothing:
   ```bash
   ssh brice@flyfun.aero 'cd ~/flyfunboarding/server && docker compose build -q --pull && docker run --rm server-flyfunboarding-api:latest python -c "import app.main; from app.services.airport_service import AirportService as A; assert A.get_airport_by_icao(\"EGLL\"); print(\"image starts\")"'
   ```
   `--pull` takes the newest `python:3.13-slim`, i.e. its Debian security fixes. The
   airport lookup fails if the checkout has the Git LFS pointer instead of `airports.db`. No
   `image starts` → stop: put the tag back (`docker tag server-flyfunboarding-api:pre-TARGET_SHORT
   server-flyfunboarding-api:latest`) and diagnose.
3. SQL that goes before the switch, if any ("Schema change"). Then switch (a few seconds
   without the API):
   ```bash
   ssh brice@flyfun.aero 'cd ~/flyfunboarding/server && docker compose up -d --wait && docker compose ps'
   ```

## Verify (the deploy isn't done until this passes)

```bash
ssh brice@flyfun.aero 'cd ~/flyfunboarding/server && H="find app templates static -type f ! -name \"*.pyc\" -exec sha256sum {} + | sort -k2 | sha256sum" && sh -c "$H" && docker compose exec -T flyfunboarding-api sh -c "cd /app && $H" && sha256sum < ../PRIVACY.md && docker compose exec -T flyfunboarding-api sha256sum /app/PRIVACY.md && git status --porcelain && docker inspect -f "{{.Created}} {{.State.Health.Status}} restarts={{.RestartCount}}" flyfunboarding-api && docker compose logs --since SINCE 2>&1 | grep -iE "traceback|error|critical" | tail -20'
for p in health api/v1/status api/v1/airline/none/ticket/list static/js/qrcode.min.js privacy; do printf '%s ' $p; curl -s -o /dev/null -w '%{http_code}\n' https://boarding.flyfun.aero/$p; done
```

- Two pairs of hashes, each pair **equal** (the code, then `PRIVACY.md`, in the container are the commit pulled), nothing after them
  from `git status`, created after `SINCE`, `healthy`, `restarts=0`, no log lines.
- `200 200 401 200 200`. The 401 matters: airline routes must refuse a call without a token. A
  `chroma-trace-id` header or a 502 means Caddy (`deployment.md`, gotcha 1).
- Exercise what this range changed, once, read-only where possible. Anything that needs a
  signed-in airline, or a Wallet pass, is for the user: say exactly what to try on the iPhone.
  Never point the contract test or the test suite at production: they create airlines.
- Look at the logs again after ~5 minutes.

Any problem → not deployed: diagnose or roll back. Never report success on a partial check.

## Roll back

```bash
ssh brice@flyfun.aero 'cd ~/flyfunboarding/server && git checkout -q SERVER_SHA && docker tag server-flyfunboarding-api:pre-TARGET_SHORT server-flyfunboarding-api:latest && docker compose up -d --no-build --wait'
```

Use the kept image: rebuilding the old commit could install other dependencies. The checkout
goes back too, for the compose file and `images/`. Then run Verify. SQL isn't undone: say what
stays. The checkout is now detached; the next deploy starts with `git checkout main`, once the
problem is fixed on `main`.

## Schema change

- Back up the tables first, to `~/backups/` on the droplet, and check that the file isn't empty.
- Write the SQL to a file in `$CLAUDE_JOB_DIR/tmp` and pipe it through ssh: nested quoting
  breaks. Credentials come from the container's own environment, never on the command line.
- The SQL is shown in the report and covered by the same "yes". Deleting or rewriting rows
  needs its own yes, with the list of what is affected.

## Rollback images

Each deploy leaves a `server-flyfunboarding-api:pre-*` image (400 MB, mostly shared layers).
Keep the last two; list the older ones and ask before `docker rmi`. The droplet is shared: never
`docker system prune`, and no image that isn't `server-flyfunboarding-api`.

## Summary

Commits deployed, tests, verify results, rollback tag, SQL or config done or still pending, what
the user should try on the iPhone, and whether an app release was waiting for this
(`/release-ios`). Issues of outside reporters (`Addresses #N`) that are now live: list them and
offer to comment and close. Update memory notes that call this work pending.
