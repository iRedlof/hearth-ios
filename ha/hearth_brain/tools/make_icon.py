# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow>=11"]
# ///
"""Draws the Hearth Brain add-on icon: an EV charging station in Hearth's palette.

The icon is drawn from shapes only (no fonts, no external assets) at 4x and scaled down, so the
edges are smooth. It writes, all RGBA:

- ha/hearth_brain/icon.png (256 x 256): the add-on's icon in the Add-on Store;
- ha/custom_components/hearth_brain/brand/icon.png (256 x 256) and icon@2x.png (512 x 512): the
  integration's icon, which Home Assistant serves from a custom integration's brand/ folder.

    uv run ha/hearth_brain/tools/make_icon.py

The colors are HearthKit's tokens (HearthKit/Sources/HearthKit/Design/HearthColor.swift): a
dark card tile so the icon reads on both the light and the dark Home Assistant themes, the warm
page color for the station, and Hearth's dark-theme green for the charging bolt.
"""

from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 256
SCALE = 4
CANVAS = SIZE * SCALE

CARD_DARK = (0x1D, 0x1C, 0x1B, 0xFF)  # HearthColor.cardDark: the tile
LINE_DARK = (0x3A, 0x38, 0x35, 0xFF)  # a hairline ring, so the tile edge shows on a dark page
PAGE_LIGHT = (0xF5, 0xF3, 0xEF, 0xFF)  # HearthColor.pageLight: the station
GREEN_DARK = (0x7F, 0xD3, 0xA0, 0xFF)  # HearthColor.greenDark: the bolt and the screen glow
WIDGET_PEACH = (0xFF, 0xD4, 0xB3, 0xFF)  # HearthColor.widgetPreviewBgLight: the cable

HA_DIR = Path(__file__).resolve().parent.parent.parent
BRAND = HA_DIR / "custom_components" / "hearth_brain" / "brand"
# Each file and the size it is scaled to.
OUTPUTS = (
    (HA_DIR / "hearth_brain" / "icon.png", SIZE),
    (BRAND / "icon.png", SIZE),
    (BRAND / "icon@2x.png", SIZE * 2),
)


def px(value: float) -> int:
    """A coordinate on the 256-point grid, in canvas pixels."""
    return round(value * SCALE)


def box(x0: float, y0: float, x1: float, y1: float) -> tuple[int, int, int, int]:
    return (px(x0), px(y0), px(x1), px(y1))


def draw_tile(d: ImageDraw.ImageDraw) -> None:
    d.rounded_rectangle(box(8, 8, 248, 248), radius=px(56), fill=LINE_DARK)
    d.rounded_rectangle(box(11, 11, 245, 245), radius=px(53), fill=CARD_DARK)


def draw_station(d: ImageDraw.ImageDraw) -> None:
    # The pillar, its base and the screen window.
    d.rounded_rectangle(box(62, 52, 154, 200), radius=px(18), fill=PAGE_LIGHT)
    d.rounded_rectangle(box(48, 192, 168, 210), radius=px(7), fill=PAGE_LIGHT)
    d.rounded_rectangle(box(76, 68, 140, 104), radius=px(8), fill=CARD_DARK)
    d.rounded_rectangle(box(84, 76, 132, 96), radius=px(4), fill=GREEN_DARK)
    # The charging bolt on the pillar.
    bolt = [(114, 116), (90, 152), (106, 152), (100, 182), (126, 142), (110, 142), (118, 116)]
    d.polygon([(px(x), px(y)) for x, y in bolt], fill=CARD_DARK)


def draw_cable(d: ImageDraw.ImageDraw) -> None:
    width = px(9)
    # Out of the pillar's side low down, right, and up into the nozzle's handle.
    d.line([(px(150), px(175.5)), (px(176), px(175.5))], fill=WIDGET_PEACH, width=width)
    d.arc(box(154, 136, 198, 180), start=0, end=90, fill=WIDGET_PEACH, width=width)
    d.line([(px(193.5), px(160)), (px(193.5), px(146))], fill=WIDGET_PEACH, width=width)
    # The nozzle resting in its holster on the pillar.
    d.rounded_rectangle(box(180, 82, 206, 118), radius=px(7), fill=PAGE_LIGHT)
    d.rounded_rectangle(box(187, 118, 199, 150), radius=px(4), fill=PAGE_LIGHT)
    d.rounded_rectangle(box(186, 70, 192, 84), radius=px(2), fill=PAGE_LIGHT)
    d.rounded_rectangle(box(194, 70, 200, 84), radius=px(2), fill=PAGE_LIGHT)


def main() -> None:
    image = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    d = ImageDraw.Draw(image)
    draw_tile(d)
    draw_station(d)
    draw_cable(d)
    for path, size in OUTPUTS:
        path.parent.mkdir(parents=True, exist_ok=True)
        image.resize((size, size), Image.Resampling.LANCZOS).save(path, optimize=True)
        print(f"Wrote {path} ({size}x{size})")


if __name__ == "__main__":
    main()
