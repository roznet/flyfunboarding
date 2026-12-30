"""
Text a user can type, made to break out of the page: it must come out as text, in the HTML,
the style block and the QR code's data. All data here is invented.
"""
import json
import re

import pytest
from sqlalchemy import select, update

from app.database.connection import engine
from app.database.tables import airlines
from app.database.tables import settings as settings_table
from tests.airline_helper import FLIGHT, Airline

SCRIPT = "</script><script>alert(1)</script>"
QUOTES = "\"'><img src=x onerror=alert(2)>"
TEMPLATE = "{{ 7*191 }}{% raw %}"  # 1337 would mean the template ran it
STYLE = "</style><script>alert(3)</script>"

HOSTILE = [SCRIPT, QUOTES, TEMPLATE, STYLE]


def raw_markup_in(html: str) -> list[str]:
    """Pieces that may only appear escaped."""
    return [
        piece
        for piece in ("<script>alert", "<img src=x", "</style><script>", "1337")
        if piece in html
    ]


@pytest.fixture
async def hostile(client, api):
    airline = await Airline(client, api).setup(
        airline_name=QUOTES,
        aircraft={"registration": SCRIPT[:50], "type": STYLE},
        flight={**FLIGHT, "gate": QUOTES, "flightNumber": TEMPLATE},
        passenger_name=SCRIPT,
        ticket={"seatNumber": STYLE, "customLabelValue": QUOTES},
    )
    yield airline
    await airline.call("DELETE", "")


async def page_of(client, airline):
    response = await client.get(
        f"/pages/yourBoardingPass/{airline.ticket['ticket_identifier']}"
    )
    assert response.status_code == 200
    return response.text


async def test_hostile_text_is_escaped_on_the_page(client, hostile):
    html = await page_of(client, hostile)
    assert not raw_markup_in(html)
    assert "&lt;/script&gt;&lt;script&gt;alert(1)" in html  # the passenger's name, as text
    assert "{{ 7*191 }}" in html  # shown as typed, not evaluated


async def test_hostile_custom_label(client, hostile):
    await hostile.post("/settings", {"customLabel": STYLE, "customLabelEnabled": True})
    html = await page_of(client, hostile)
    assert not raw_markup_in(html)
    assert "&lt;/style&gt;" in html


async def test_qr_data_cannot_close_its_script_block(client, hostile):
    html = await page_of(client, hostile)
    blocks = re.findall(
        r'<script type="application/json" id="signature-data">(.*?)</script>', html, re.S
    )
    assert len(blocks) == 1
    assert "<" not in blocks[0]
    json.loads(blocks[0])


@pytest.mark.parametrize("color", [STYLE, "red; } body { display: none", "url(x)", "#12345g"])
async def test_hostile_color_is_refused(hostile, color):
    response = await hostile.call("POST", "/settings", {"backgroundColor": color})
    assert response.status_code == 422


async def test_hostile_color_saved_before_the_check_is_not_used(client, hostile):
    """Rows written before the API checked colors may hold anything."""
    await hostile.post("/settings", {"backgroundColor": "#102030"})
    async with engine.begin() as conn:
        airline_id = (
            await conn.execute(
                select(airlines.c.airline_id).where(
                    airlines.c.airline_identifier == hostile.identifier
                )
            )
        ).scalar_one()
        await conn.execute(
            update(settings_table)
            .where(settings_table.c.airline_id == airline_id)
            .values(
                json_data={
                    "backgroundColor": "red; } body { display: none",
                    "foregroundColor": STYLE,
                    "labelColor": "rgb(1, 2, 3)",
                }
            )
        )
    html = await page_of(client, hostile)
    style = re.search(r"<style nonce=[^>]*>(.*?)</style>", html, re.S).group(1)
    assert "display" not in style
    assert "--pass-background: rgb(189,144,71);" in style  # the default
    assert "--pass-label: rgb(1, 2, 3);" in style
    assert not raw_markup_in(html)
