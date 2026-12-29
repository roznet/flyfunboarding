"""
Configuration management using pydantic-settings.

Sources, highest priority first:
  1. process environment variables (in Docker: compose `environment:` and `env_file: .env.secrets`)
  2. server/.env.secrets  (sops-managed secrets: DB_PASSWORD, SECRET, CERTIFICATE_PASSWORD)
  3. server/.env          (plain configuration)
  4. field defaults below

Both files are resolved relative to server/, not the current directory, so scripts and
tests can run from anywhere. Values in them are taken literally: `${VAR}` is NOT expanded
(python-dotenv would expand it by default, even inside single quotes).
"""
from collections.abc import Mapping
from pathlib import Path
from datetime import date, datetime, timezone
from typing import Optional
from urllib.parse import quote_plus

from pydantic import field_validator
from pydantic_settings import (
    BaseSettings,
    DotEnvSettingsSource,
    PydanticBaseSettingsSource,
    SettingsConfigDict,
)
from pydantic_settings.sources.utils import parse_env_vars
from dotenv import dotenv_values

SERVER_DIR = Path(__file__).resolve().parent.parent  # server/app -> server

# Keys that must come from .env.secrets (or the environment) - see Settings.missing_secrets()
REQUIRED_SECRETS = ("DB_PASSWORD", "SECRET")


class LiteralDotEnvSettingsSource(DotEnvSettingsSource):
    """Dotenv source that never interpolates ${VAR}: secrets can contain `$` safely."""

    def _read_env_file(self, file_path: Path) -> Mapping[str, str | None]:
        file_vars = dotenv_values(
            file_path, encoding=self.env_file_encoding or "utf8", interpolate=False
        )
        return parse_env_vars(
            file_vars, self.case_sensitive, self.env_ignore_empty, self.env_parse_none_str
        )


class Settings(BaseSettings):
    """Application settings loaded from environment variables."""

    model_config = SettingsConfigDict(
        # plain config, then the sops-managed secrets file; later files win on duplicates
        env_file=(SERVER_DIR / ".env", SERVER_DIR / ".env.secrets"),
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )

    @classmethod
    def settings_customise_sources(
        cls,
        settings_cls: type[BaseSettings],
        init_settings: PydanticBaseSettingsSource,
        env_settings: PydanticBaseSettingsSource,
        dotenv_settings: PydanticBaseSettingsSource,
        file_secret_settings: PydanticBaseSettingsSource,
    ) -> tuple[PydanticBaseSettingsSource, ...]:
        # Same order as the default, with the dotenv source swapped for a non-interpolating
        # one (keeps any _env_file override passed to Settings()).
        assert isinstance(dotenv_settings, DotEnvSettingsSource)
        literal_dotenv = LiteralDotEnvSettingsSource(
            settings_cls,
            env_file=dotenv_settings.env_file,
            env_file_encoding=dotenv_settings.env_file_encoding,
        )
        return init_settings, env_settings, literal_dotenv, file_secret_settings

    def missing_secrets(self) -> list[str]:
        """Names of REQUIRED_SECRETS that are empty (e.g. .env.secrets missing)."""
        return [name for name in REQUIRED_SECRETS if not getattr(self, name)]

    # Base directory (for relative paths)
    BASE_DIR: Path = Path(__file__).parent.parent

    # Database Configuration
    DB_HOST: str = "localhost"
    DB_PORT: int = 3306
    DB_USER: str = ""
    DB_PASSWORD: str = ""
    DB_NAME: str = "flyfunboarding"

    # Apple Wallet PKPass Configuration
    CERTIFICATE_PATH: Path = BASE_DIR / "certs" / "certificate.pem"
    CERTIFICATE_PASSWORD: str = ""
    WWDR_PATH: Path = BASE_DIR / "certs" / "AppleWWDRCA.pem"

    # File Paths
    KEYS_PATH: Path = BASE_DIR / "keys"
    IMAGES_PATH: Path = BASE_DIR / "images"

    # Security
    SECRET: str = ""
    USE_PUBLIC_KEY_SIGNATURE: bool = True

    # Sign in with Apple: bundle ids whose identity tokens are accepted (comma-separated)
    APPLE_APP_IDS: str = "net.ro-z.flyfunboarding"
    # Last day (UTC) that app versions without verified sign-in work: until then an Apple
    # id is accepted unverified, for airlines that haven't upgraded. None = no end date.
    LEGACY_AUTH_UNTIL: Optional[date] = None

    @field_validator("LEGACY_AUTH_UNTIL", mode="before")
    @classmethod
    def _empty_date_is_none(cls, value):
        return None if value == "" else value  # compose passes an unset variable as ""

    @property
    def apple_app_ids_list(self) -> list[str]:
        return [app_id.strip() for app_id in self.APPLE_APP_IDS.split(",") if app_id.strip()]

    @property
    def legacy_auth_allowed(self) -> bool:
        return (
            self.LEGACY_AUTH_UNTIL is None
            or datetime.now(timezone.utc).date() <= self.LEGACY_AUTH_UNTIL
        )

    # FlyFun sign-in (POST airline/flyfun, issue #22). Off by default, so the server can be
    # deployed before FlyFun redeems tickets for boarding. designs/server-architecture.md,
    # "FlyFun sign-in". This server never holds JWT_SECRET, the shared database password or
    # a FlyFun login: only a 60 s ticket it redeems at FLYFUN_URL.
    FLYFUN_SIGNIN: bool = False
    FLYFUN_URL: str = "https://weather.flyfun.aero"  # https only, unless DEBUG
    FLYFUN_APP: str = "boarding"  # the audience FlyFun issues our tickets for
    # Read-only access to FlyFun's users table, to end the access of deleted, suspended or
    # signed-out-everywhere users. A MySQL user with SELECT on three columns only
    # (users.id, approved, tokens_valid_after), never the shared database user.
    # Required in production once FLYFUN_SIGNIN is on; optional with DEBUG.
    FLYFUN_DB_HOST: str = ""
    FLYFUN_DB_PORT: int = 3306
    FLYFUN_DB_USER: str = ""
    FLYFUN_DB_PASSWORD: str = ""  # in .env.secrets
    FLYFUN_DB_NAME: str = ""
    # Tokens of an airline linked to a FlyFun user stop working this long after they were
    # issued (or after the link, for older ones). The app asks for a new ticket.
    LINKED_TOKEN_DAYS: int = 90

    @property
    def flyfun_users_configured(self) -> bool:
        return bool(self.FLYFUN_DB_HOST and self.FLYFUN_DB_USER and self.FLYFUN_DB_NAME)

    def flyfun_problems(self) -> list[str]:
        """Why the server must not start with this FlyFun configuration (empty: fine)."""
        problems = []
        if not self.FLYFUN_SIGNIN or self.DEBUG:
            return problems
        if not self.FLYFUN_URL.startswith("https://"):
            problems.append("FLYFUN_URL must be https")
        if not self.flyfun_users_configured:
            problems.append(
                "FLYFUN_DB_HOST, FLYFUN_DB_USER and FLYFUN_DB_NAME are required with FLYFUN_SIGNIN"
            )
        return problems

    def get_flyfun_users_url(self) -> str:
        return (
            f"mysql+aiomysql://{quote_plus(self.FLYFUN_DB_USER)}:"
            f"{quote_plus(self.FLYFUN_DB_PASSWORD)}"
            f"@{self.FLYFUN_DB_HOST}:{self.FLYFUN_DB_PORT}/{self.FLYFUN_DB_NAME}"
        )

    # API Configuration
    API_VERSION: str = "v1"
    DEBUG: bool = False

    @property
    def api_prefix(self) -> str:
        """API route prefix: /api/v1, /api/v2, etc."""
        return f"/api/{self.API_VERSION}"

    def get_database_url(self) -> str:
        """Get the database connection URL."""
        return (
            f"mysql+aiomysql://{self.DB_USER}:{self.DB_PASSWORD}"
            f"@{self.DB_HOST}:{self.DB_PORT}/{self.DB_NAME}"
        )


# Global settings instance
settings = Settings()

