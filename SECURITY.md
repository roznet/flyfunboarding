# Security Policy

Fly Fun Boarding is a personal, open-source project run by a single developer. It issues
joke boarding passes for private flights. This document explains how to report a security
problem and how a suspected personal-data breach is handled. What the server stores is in
[`PRIVACY.md`](./PRIVACY.md).

## Reporting a vulnerability or suspected breach

- **Preferred:** GitHub's private **"Report a vulnerability"** button, under the repository's
  **Security** tab. It opens a private security advisory that only the maintainer can see.
- Please do **not** open a public issue or pull request for a vulnerability: this repository
  is public, so that would disclose it to everyone before it is fixed.

Please include what you found, how to reproduce it and, if relevant, what data you think may
be affected. I will acknowledge the report as quickly as I can.

## The rule this app is built around

Boarding runs next to other FlyFun apps, some of which hold passport data. **A break-in here
must not help anyone get into another FlyFun app.** So the boarding server never holds the
keys or passwords of the other apps, nor a FlyFun sign-in, and stores nothing about a
passenger beyond a name. A report that shows a way around this is treated as severe.

## What a breach could look like here

- **Database exposure.** Airline names, Sign in with Apple identifiers, aircraft, flights and
  the names pilots typed for their passengers (see `PRIVACY.md`). Low sensitivity, still
  reportable.
- **A ticket link reaching someone else.** The link is the only key to a boarding pass page:
  whoever has it sees the passenger's name and the flight. Deleting the ticket ends it.
- **Stolen access token.** Lets someone read and change that airline's passengers, flights and
  tickets. Signing out on the device revokes that token; deleting the airline removes all.
- **Compromise of the running server.** Could expose everything above and the per-airline
  signing keys (a new key invalidates that airline's tickets). It must not expose anything of
  the other FlyFun apps: if it does, that is a flaw in this design, to report.
- **Client-side issues.** A bug in the iOS app that exposes data on the pilot's device.

## Personal-data breach process (UK GDPR Art. 33-34)

The controller is established in the **United Kingdom**, so the lead supervisory authority is
the **Information Commissioner's Office (ICO)**. When a breach is suspected:

1. **Record it**: time of discovery, the facts, the data and people possibly affected, and
   every action taken (Art. 33(5): every breach is documented, reported or not).
2. **Contain and assess**: stop the exposure, then judge the risk to the people affected.
3. **Notify the ICO within 72 hours** of becoming aware, unless the breach is unlikely to
   result in a risk to people's rights and freedoms.
4. **Notify affected users** without undue delay if the breach is high risk to them, in plain
   language: what happened, the likely consequences, what was done, and a contact point.
5. **Cross-border users**: if users in the EU/EEA are affected, the relevant EU authority is
   notified too.

## Scope

The boarding server (`boarding.flyfun.aero`), the iOS app and their source code in this
repository. Infrastructure and platform providers (DigitalOcean, Apple) run their own
security and breach-notification processes.
