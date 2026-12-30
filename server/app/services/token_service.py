"""
Airline access tokens issued after a verified Sign in with Apple, one per sign-in.

Only the SHA-256 of a token is stored. Revoked rows are kept on purpose: an airline with
any row here has moved to verified sign-in, and its Apple id stops being accepted as a
Bearer token for good (see has_verified_sign_in).
"""
import hashlib
import secrets

from sqlalchemy import func, insert, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.database.tables import airline_tokens

TOKEN_PREFIX = "ffb_"


def hash_token(token: str) -> str:
    # Plain SHA-256 is enough: tokens are 256 random bits, there is nothing to brute-force
    return hashlib.sha256(token.encode()).hexdigest()


async def issue_token(airline_id: int, db: AsyncSession) -> str:
    """Create a token. The caller commits."""
    token = TOKEN_PREFIX + secrets.token_urlsafe(32)
    await db.execute(
        insert(airline_tokens).values(airline_id=airline_id, token_hash=hash_token(token))
    )
    return token


async def find_token(token: str, airline_id: int, db: AsyncSession) -> tuple[int, int] | None:
    """(token_id, created as epoch seconds) of this airline's active token, or None."""
    result = await db.execute(
        select(airline_tokens.c.token_id, func.unix_timestamp(airline_tokens.c.created)).where(
            airline_tokens.c.token_hash == hash_token(token),
            airline_tokens.c.airline_id == airline_id,
            airline_tokens.c.revoked.is_(None),
        )
    )
    row = result.first()
    return None if row is None else (row[0], int(row[1]))


async def revoke_token(token_id: int, db: AsyncSession) -> None:
    await db.execute(
        update(airline_tokens)
        .where(airline_tokens.c.token_id == token_id)
        .values(revoked=func.now())
    )
    await db.commit()


async def revoke_all_tokens(airline_id: int, db: AsyncSession) -> None:
    """Every device signs in again. The caller commits."""
    await db.execute(
        update(airline_tokens)
        .where(airline_tokens.c.airline_id == airline_id, airline_tokens.c.revoked.is_(None))
        .values(revoked=func.now())
    )


async def has_verified_sign_in(airline_id: int, db: AsyncSession) -> bool:
    """True once the airline has signed in with a verified Apple identity token."""
    result = await db.execute(
        select(airline_tokens.c.token_id).where(airline_tokens.c.airline_id == airline_id).limit(1)
    )
    return result.first() is not None
