"""The privacy policy page, rendered from PRIVACY.md (app/routers/privacy.py)."""
import re

from app.routers.privacy import policy_path


async def test_page_shows_every_section_of_the_policy(client):
    response = await client.get("/privacy")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/html")

    titles = re.findall(r"^## (.+)$", policy_path().read_text(encoding="utf-8"), re.M)
    assert titles
    shown = re.findall(r"<h2[^>]*>(.+?)</h2>", response.text)
    assert shown == titles


async def test_page_loads_under_the_strict_csp(client):
    response = await client.get("/privacy")
    csp = response.headers["content-security-policy"]
    assert "default-src 'none'" in csp and "style-src 'self'" in csp
    assert "<style" not in response.text and "<script" not in response.text
    stylesheet = re.search(r'<link rel="stylesheet" href="([^"]+)"', response.text).group(1)
    assert (await client.get(stylesheet)).status_code == 200


async def test_addresses_are_links(client):
    html = (await client.get("/privacy")).text
    assert 'href="https://weather.flyfun.aero/privacy.html"' in html
