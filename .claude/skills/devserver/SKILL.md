---
name: devserver
description: Start, restart or stop the local boarding server with https in a tmux session, for the iOS simulator and the contract test (https://localhost.ro-z.me:8443). Runs the checkout or worktree you are in, with the main checkout's venv. Mac only.
disable-model-invocation: true
---

# Local dev server

Run the FastAPI server of **this checkout** in the tmux session `boarding`, with https on
port 8443, so the simulator reaches it at `https://localhost.ro-z.me:8443`. Used by the app on
the simulator and by the contract test (`designs/ios-server-contract.md`, last section).
Ported from flyfun-forms' `devserver`, adapted to this repo's venv rule.

`/devserver` starts or restarts it; `/devserver stop` kills the session; `/devserver status`
only reports (Step 4, no changes).

## Step 1 — The checkout

```bash
PROJECT_ROOT=$(git rev-parse --show-toplevel)
MAIN_ROOT=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
```

`PROJECT_ROOT` is the checkout or worktree you are in: its code is what runs. `MAIN_ROOT` is
the main checkout, which holds the only venv.

## Step 2 — The venv (`CLAUDE.md`, "Build and test")

Only the main checkout has a venv, `$MAIN_ROOT/server/venv`; worktrees use it too. Never
create one in a worktree, and never `pip install -e` from a worktree: the editable install
would then point at that worktree for every other checkout.

```bash
PY="$MAIN_ROOT/server/venv/bin/python"
[ -x "$PY" ] || echo "no venv in the main checkout"
cd "$PROJECT_ROOT/server" && "$PY" -c "import app, os; print(os.path.dirname(app.__file__))"
```

No venv → tell the user and stop (`server/README.md`, "Setup", in the main checkout).

The last line must print `$PROJECT_ROOT/server/app`. The server is started with `python -m`
from `$PROJECT_ROOT/server`, which puts that folder first on the path, the same way
`python -m pytest` makes a worktree test its own code. If it prints another checkout's path,
stop and say so: the server would run the wrong code.

## Step 3 — Settings and the database (blocking)

The server reads `server/.env` and `server/.env.secrets` of the checkout it runs from
(`app/config.py`). A worktree made by Claude gets copies through `.worktreeinclude`; for a
manual `git worktree add`, copy them from the main checkout.

- Missing `.env` or `.env.secrets` → tell the user and stop. Never write secret values
  yourself, never print the file, and don't read `.env.secrets` at all.
- **Local database only.** Check the host without printing anything else:
  ```bash
  grep -E '^DB_HOST=' "$PROJECT_ROOT/server/.env"; echo "DB_HOST in env: ${DB_HOST:-unset}"
  grep -c '^DB_HOST=' "$PROJECT_ROOT/server/.env.secrets"   # a count only, never the line
  ```
  `.env.secrets` and the environment win over `.env` (`server/app/config.py`). A host other
  than `localhost` or `127.0.0.1`, or a non-zero count in `.env.secrets` → stop and say so.
  No `DB_HOST` anywhere is fine: the default is `localhost`. The dev server and the tests
  write to that database (the tests create airlines and delete them).
- MySQL must be running: `mysqladmin ping -h 127.0.0.1` (or `brew services list | grep mysql`).
  Not running → tell the user; don't start or change it yourself.
- `LEGACY_AUTH_UNTIL` must be empty or in the future for the contract test
  (`grep -E '^LEGACY_AUTH_UNTIL=' "$PROJECT_ROOT/server/.env"`).

## Step 4 — An existing session

One session for the whole machine, because the simulator expects port 8443.

```bash
tmux has-session -t boarding 2>/dev/null && tmux display-message -t boarding -p '#{pane_current_path}'
```

- **No session** → Step 5.
- **Another checkout** → `tmux kill-session -t boarding`, tell the user which checkout it was
  serving, go on to Step 5.
- **This checkout** (`$PROJECT_ROOT/server`) → `uvicorn --reload` picks up Python changes,
  but not `.env`, `.env.secrets`, `templates/` or `images/`. Restart if any of these changed
  since the session started:
  ```bash
  created=$(tmux display-message -t boarding -p '#{session_created}')
  ref=$(mktemp); touch -t "$(date -r "$created" +%Y%m%d%H%M.%S)" "$ref"
  find "$PROJECT_ROOT/server/.env" "$PROJECT_ROOT/server/.env.secrets" \
       "$PROJECT_ROOT/server/templates" "$PROJECT_ROOT/images" -type f -newer "$ref"
  ```
  Nothing listed → report that it is already running (Step 7) and stop. Files listed →
  `tmux kill-session -t boarding`, go on to Step 5, and say which files caused the restart.

`/devserver stop`: kill the session if it exists, say which checkout it was serving, stop.

Then check that nothing else holds the port. Weather's `wb-https` and forms' `flightforms`
also use 8443 on this Mac:

```bash
lsof -nP -iTCP:8443 -sTCP:LISTEN
```

A listener that isn't this repo's `boarding` session (just killed, or kept above) → stop and
name it (command, pid, its working directory with `lsof -p <pid> | grep cwd`). Otherwise the
health check in Step 6 could be answered by the other app.

## Step 5 — Certificates

```bash
SSL_CERT=/usr/local/etc/letsencrypt/live/ro-z.me/fullchain.pem
SSL_KEY=/usr/local/etc/letsencrypt/live/ro-z.me/privkey.pem
ls "$SSL_CERT" "$SSL_KEY"
```

Either missing → tell the user and stop. Never copy or print the key.

## Step 6 — Start

```bash
tmux new-session -d -s boarding -c "$PROJECT_ROOT/server"
tmux send-keys -t boarding "$PY -m uvicorn app.main:app --reload --host ::1 --port 8443 --ssl-certfile $SSL_CERT --ssl-keyfile $SSL_KEY" Enter
sleep 3; curl -s --ipv6 https://localhost.ro-z.me:8443/health; echo
tmux capture-pane -t boarding -p | tail -15
```

`::1`, the IPv6 loopback, never `0.0.0.0` or `::`: the simulator runs on this Mac and nothing
else needs it. `localhost.ro-z.me` resolves to both `127.0.0.1` and `::1`, and macOS and iOS
try `::1` first without reliably falling back, so a server on `127.0.0.1` alone looks down to
the app while `curl` (which falls back) says it is up. Same choice as flyfun-weather. The health
call must answer; otherwise show the pane's last lines (a missing secret is named at
startup, `app/main.py` lifespan).

## Step 7 — Report

- Server at **https://localhost.ro-z.me:8443**, serving `<PROJECT_ROOT>` at `<git rev-parse --short HEAD>`
- Attach with `tmux attach -t boarding`; stop with `/devserver stop`
- `--reload` follows Python changes; `.env`, templates and images need `/devserver` again
- For the app: `flyfun_base_url_simulator` in `app/flyfunboarding/secrets.json` points here
  (`designs/ios-server-contract.md`, "Checking the Contract"); put it back before an archive
