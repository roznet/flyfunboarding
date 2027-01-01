"""
The privacy policy at /privacy, rendered from the repo's PRIVACY.md (as flyfun-forms does).

The App Store links here, so it needs no sign-in. PRIVACY.md is the only source: it is at the
repo root in a checkout, and next to app/ in the image (Dockerfile).

The file is trusted: it is rendered without sanitising, so never pass text from users through here.
"""
import re
from functools import lru_cache
from pathlib import Path

import markdown
from fastapi import APIRouter, Request
from fastapi.responses import HTMLResponse
from fastapi.templating import Jinja2Templates
from markupsafe import Markup

router = APIRouter()

SERVER_DIR = Path(__file__).resolve().parents[2]
REPO_URL = "https://github.com/roznet/flyfunboarding"

templates = Jinja2Templates(directory=str(SERVER_DIR / "templates"))


def policy_path() -> Path:
    in_image = SERVER_DIR / "PRIVACY.md"
    return in_image if in_image.exists() else SERVER_DIR.parent / "PRIVACY.md"


@lru_cache(maxsize=1)
def policy_html() -> str:
    text = policy_path().read_text(encoding="utf-8")
    # Bare addresses in parentheses become links, as on GitHub
    text = re.sub(r"\((https://[^\s)]+)\)", r"(<\1>)", text)
    html = markdown.markdown(text, extensions=["tables", "toc"])
    # Links to other files of the repo go to GitHub
    return re.sub(
        r'href="(?!https?:|mailto:|#)(?:\./)?([^"]+)"',
        rf'href="{REPO_URL}/blob/main/\1"',
        html,
    )


@router.get("/privacy", response_class=HTMLResponse)
async def privacy(request: Request):
    return templates.TemplateResponse(
        request, "privacy.html", {"policy": Markup(policy_html()), "repo_url": REPO_URL}
    )
