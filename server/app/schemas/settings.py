"""
API schemas for Settings endpoints.
"""
import re
from typing import Annotated, Optional
from pydantic import AfterValidator, BaseModel, Field

from app.core.limits import TEXT


def check_color(value: str) -> str:
    """
    Only rgb(r, g, b) or #rrggbb: it ends up in the style sheet of the boarding pass page.
    The iPhone's color picker can go a little outside 0-255, that is brought back in.
    """
    if re.fullmatch(r"#[0-9a-fA-F]{6}", value):
        return value
    match = re.fullmatch(r"rgb\( ?(-?[0-9]{1,4}), ?(-?[0-9]{1,4}), ?(-?[0-9]{1,4}) ?\)", value)
    if not match:
        raise ValueError("must be rgb(r, g, b) or #rrggbb")
    channels = [int(x) for x in match.groups()]
    if all(0 <= x <= 255 for x in channels):
        return value
    return "rgb({}, {}, {})".format(*(min(255, max(0, x)) for x in channels))


Color = Annotated[str, AfterValidator(check_color)]


class SettingsUpdate(BaseModel):
    """Schema for updating settings."""
    background_color: Optional[Color] = Field(None, alias="backgroundColor")
    foreground_color: Optional[Color] = Field(None, alias="foregroundColor")
    label_color: Optional[Color] = Field(None, alias="labelColor")
    custom_label: Optional[str] = Field(None, alias="customLabel", max_length=TEXT)
    custom_label_enabled: Optional[bool] = Field(None, alias="customLabelEnabled")

    class Config:
        populate_by_name = True


class SettingsResponse(BaseModel):
    """Schema for settings API responses."""
    background_color: str = Field(..., alias="backgroundColor")
    foreground_color: str = Field(..., alias="foregroundColor")
    label_color: str = Field(..., alias="labelColor")
    custom_label: str = Field(..., alias="customLabel")
    custom_label_enabled: bool = Field(..., alias="customLabelEnabled")

    class Config:
        populate_by_name = True

