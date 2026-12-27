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

## Legacy: Apple id as Bearer token

App versions before verified sign-in send only `apple_identifier` to `airline/create` and use
it as the Bearer token. This is accepted only while both are true:

- the airline has never used verified sign-in (no row in `AirlineTokens`, revoked ones count);
- today (UTC) is not after `LEGACY_AUTH_UNTIL` (empty = no end date).

Otherwise: 401 as a Bearer token, 403 on `airline/create`. So once an airline signs in from
the new app, its devices with an old version must update.

**The unverified path stays open until `LEGACY_AUTH_UNTIL` is set and has passed.**

## System authentication

`SystemAuth` checks `Bearer <SECRET>` (`server/.env.secrets`). No route uses it today.
`SECRET` is also the salt of the QR code hashes.
