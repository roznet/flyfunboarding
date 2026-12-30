# Fly Fun Boarding

> iOS + FastAPI app for issuing boarding passes with Apple Wallet PKPass generation

## Architecture Docs

### server-architecture
FastAPI server: layers (config → database → repository → models → routers → services), auth system, PHP-compatible JSON serialization.
Key exports: `app`, `settings`, `BaseJsonModel`, `BaseRepository`
→ Full doc: server-architecture.md

### ios-app
SwiftUI app: project layout (synchronized folders, what the app folder leaves out), packages, server calls and errors, offline airport lookup, String Catalog, CI, and the 4.0 rewrite's choices.
→ Full doc: ios-app.md

### deployment
Infrastructure on DigitalOcean: Docker, Caddy reverse proxy, certificate handling, environment setup, and hard-won deployment gotchas.
→ Full doc: deployment.md

### ios-server-contract
API contract between iOS app and server: URL construction, auth patterns, JSON field naming, date formats, and boarding pass sharing.
→ Full doc: ios-server-contract.md

### stage-labels
Labels that say what each issue or PR needs from the owner, kept by an Action and the skills through `scripts/stage_labels.py`. Port of flyfun-weather's.
→ Full doc: stage-labels.md

## Historical (Migration, in `archive/`)

### droplet-migration-plan
Step-by-step migration from PHP/ro-z.net to Python/flyfun.aero. Completed Feb 2026.
→ Full doc: archive/droplet-migration-plan.md

### MIGRATION_DESIGN
Original PHP-to-Python migration design. Superseded by actual implementation.
→ Full doc: archive/MIGRATION_DESIGN.md

### IMPLEMENTATION_PLAN
Phase-by-phase implementation checklist. All phases complete.
→ Full doc: archive/IMPLEMENTATION_PLAN.md
