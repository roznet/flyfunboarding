# Authentication

## Airline authentication

Every `/api/v1/airline/{airline_identifier}/...` route needs `Authorization: Bearer <token>`
(`CurrentAirline` in `app/dependencies.py`).

1. The app gets an **identity token** from Sign in with Apple, with the SHA-256 (hex) of a
   random nonce set on the request.
2. `POST /api/v1/airline/create` with `identity_token`, the raw `nonce` and optionally
   `airline_name`. The server checks Apple's signature, issuer, audience (`APPLE_APP_IDS`),
   expiry and nonce (`app/services/apple_identity.py`), and takes the Apple id from the token.
3. The response has a `token` (`ffb_...`): the Bearer token from then on. It is shown once;
   the database only has its SHA-256 (`AirlineTokens`, one row per sign-in).

```bash
curl https://<host>/api/v1/airline/<airline_identifier>/aircraft/list \
  -H "Authorization: Bearer ffb_..."
```

- `DELETE /airline/{id}/token` signs out: it revokes the token used for the request.
- `POST /airline/{id}` with `airline_name` renames the airline.
- `DELETE /airline/{id}` deletes the airline, its data, its tokens and its key files.

## FlyFun sign-in

With `FLYFUN_SIGNIN=true` (404 otherwise), `POST /api/v1/airline/flyfun` takes `ticket` (and
optionally `airline_name`): a 60-second, single-use ticket that FlyFun issued to a signed-in
user for `boarding`. The server redeems it at `FLYFUN_URL` over https, learns the FlyFun user
id, and returns that user's airline and an `ffb_` token, as above. It never sees a FlyFun
session, `JWT_SECRET` or the shared database password. `POST /airline/{id}/link` with a ticket
and an `ffb_` token of the last 10 minutes links an existing airline to a FlyFun account: its
owner just signed in with Apple. `POST /airline/unlink` with a new Apple identity token takes
it back and ends all its tokens.

For an airline linked to a FlyFun user, every request also needs: an `ffb_` token under 90
days old (`LINKED_TOKEN_DAYS`, counted from the link for older tokens), and the FlyFun user
still there, approved, and not logged out everywhere since the token was issued. The server
asks FlyFun over https once an hour, for all its users, and keeps the answers. The airline of a
deleted FlyFun user is deleted once FlyFun has said so twice, 20 hours apart. Rules and
choices: `designs/server-architecture.md`, "FlyFun sign-in".

## Legacy: Apple id as Bearer token

App versions before verified sign-in send only `apple_identifier` to `airline/create` and use
it as the Bearer token. This is accepted only while both are true:

- the airline has never used verified sign-in (no row in `AirlineTokens`, revoked ones count);
- today (UTC) is not after `LEGACY_AUTH_UNTIL` (empty = no end date).

Otherwise: 401 as a Bearer token, 403 on `airline/create`. Never on an airline linked to a
FlyFun user. So once an airline signs in from
the new app, its devices with an old version must update.

**The unverified path stays open until `LEGACY_AUTH_UNTIL` is set and has passed.**

## System authentication

`SystemAuth` checks `Bearer <SECRET>` (`server/.env.secrets`). No route uses it today.
`SECRET` is also the salt of the QR code hashes.
