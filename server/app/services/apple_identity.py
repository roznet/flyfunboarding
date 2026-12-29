"""
Verification of Sign in with Apple identity tokens (native iOS flow).

Same approach as flyfun-common's /auth/apple/token (which is tied to that library's own
user accounts, so it can't be imported here).
"""
import hashlib
import hmac
import logging

import jwt

from app.config import settings
from app.services.signature_service import KEY_NAME_PREFIX, is_safe_key_name

logger = logging.getLogger(__name__)

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys"

_jwks_client: jwt.PyJWKClient | None = None


class InvalidIdentityToken(Exception):
    """The token isn't a valid Apple identity token for this app."""


class AppleUnavailable(Exception):
    """Apple's public keys can't be fetched: not the caller's fault."""


def _signing_key(identity_token: str):
    """Apple's public key for this token. Unknown key ids refetch at most once a minute."""
    global _jwks_client
    if _jwks_client is None:
        _jwks_client = jwt.PyJWKClient(APPLE_JWKS_URL, cache_keys=True, cooldown_duration=60.0)
    return _jwks_client.get_signing_key_from_jwt(identity_token).key


def verify_identity_token(identity_token: str, nonce: str) -> str:
    """
    Return the Apple user id ("sub") of a valid identity token.

    The app sets sha256(nonce) in hex as the Apple request's nonce and sends us the raw
    value, so a leaked identity token alone can't be redeemed.

    Blocking (may fetch Apple's keys): call it in a thread from async code.
    """
    try:
        claims = jwt.decode(
            identity_token,
            _signing_key(identity_token),
            algorithms=["RS256"],
            audience=settings.apple_app_ids_list,
            issuer=APPLE_ISSUER,
            options={"require": ["exp", "iat", "aud", "iss", "sub"]},
        )
    except jwt.PyJWKClientConnectionError as e:
        logger.error("Apple public keys fetch failed: %s", e)
        raise AppleUnavailable() from e
    except (jwt.InvalidTokenError, jwt.PyJWKClientError) as e:
        logger.warning("Apple identity token refused: %s", e)
        raise InvalidIdentityToken() from e

    expected = hashlib.sha256(nonce.encode()).hexdigest()
    if not hmac.compare_digest(str(claims.get("nonce", "")).encode(), expected.encode()):
        logger.warning("Apple identity token refused: nonce mismatch")
        raise InvalidIdentityToken()

    sub = claims["sub"]
    if not is_safe_key_name(sub) or sub.startswith(KEY_NAME_PREFIX):  # it names key files
        logger.warning("Apple identity token refused: unexpected subject format")
        raise InvalidIdentityToken()
    return sub
