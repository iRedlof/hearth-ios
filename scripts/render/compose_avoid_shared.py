#!/usr/bin/env python3
"""Composes the Avoid shared chargers renders (HearthRenderTests/AvoidSharedRenderTests) into the
owner's review files, laid out as the approved mock's: 01..07 light and dark, each one phone wide,
and 00-overview.png, the light versions side by side with a caption over each. Given the approved
mock's folder, also 00-built-vs-mock.png: each screen, mock then built, light and dark, side by side
at the same width.

    python3 -I scripts/render/compose_avoid_shared.py <raw-renders-dir> <out-dir> [<mock-dir>]
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FONT = "/System/Library/Fonts/SFNS.ttf"
SCALE = 3                      # the simulator's pixels per point
PHONE_W = 402 * SCALE


def font(points, weight="Semibold"):
    f = ImageFont.truetype(FONT, int(points * SCALE))
    f.set_variation_by_name(weight)
    return f


def page_colour(im):
    return im.getpixel((6, im.height // 2))[:3]


def ink_for(bg):
    light = sum(bg) / 3 > 128
    return ((60, 60, 67) if light else (235, 235, 245)), ((28, 28, 30) if light else (242, 242, 247))


def band(text, bg, height=46):
    """A caption band over a part: the page's own colour, the text as the page's group label."""
    im = Image.new("RGB", (PHONE_W, height * SCALE), bg)
    sub, _ = ink_for(bg)
    ImageDraw.Draw(im).text((20 * SCALE, 18 * SCALE), text.upper(), font=font(13, "Semibold"), fill=sub)
    return im


def group_gap(im, start):
    """The first row at or below `start` where a card ends and the page shows again (the column
    down the middle turns from the card's colour to the page's), so a crop never starts mid-row."""
    bg = page_colour(im)
    x = im.width // 2
    near = lambda c: sum(abs(a - b) for a, b in zip(c[:3], bg)) < 12
    in_card = not near(im.getpixel((x, start)))
    for y in range(start, im.height // 2):
        on_page = near(im.getpixel((x, y)))
        if in_card and on_page:
            return y + 4 * SCALE
        in_card = in_card or not on_page
    return start


def stack(parts, bg):
    total = sum(p.height for p in parts)
    out = Image.new("RGB", (PHONE_W, total), bg)
    y = 0
    for p in parts:
        out.paste(p, (0, y))
        y += p.height
    return out


def load(raw, name):
    return Image.open(raw / f"{name}.png").convert("RGB")


def compose(raw, out, appearance):
    a = appearance
    results = {}

    on = load(raw, f"as-01-settings-on-1-{a}")
    off = load(raw, f"as-01-settings-off-1-{a}")
    bg = page_colour(on)
    # Switch off: the ChargePoint account group alone, from its label to the linked line under it.
    off_group = off.crop((0, 118 * SCALE, PHONE_W, 552 * SCALE))
    results["01-settings-row"] = stack([band("Switch on", bg), on, band("Switch off", bg), off_group], bg)

    top = load(raw, f"as-02-excluded-0-{a}")
    frames = sorted(raw.glob(f"as-02-excluded-*-{a}.png"), key=lambda p: int(p.stem.split("-")[3]))
    foot = Image.open(frames[-1]).convert("RGB")
    bg = page_colour(top)
    # From the last level's label down to the explainer: below the first group edge under the nav keys.
    foot_part = foot.crop((0, group_gap(foot, 100 * SCALE), PHONE_W, foot.height - 20 * SCALE))
    results["02-excluded-page"] = stack([band("Top of the page", bg), top, band("Foot of the page", bg), foot_part], bg)

    card_a = load(raw, f"as-03-card-offerFree-{a}")
    card_b = load(raw, f"as-03-card-offerBusy-{a}")
    bg = page_colour(card_a)
    # The widget page down to its preview: title, the preview on its backdrop, the status line.
    cut = 462 * SCALE
    results["03-offer-card"] = stack([band("A · Other port free", bg), card_a.crop((0, 0, PHONE_W, cut)),
                                      band("B · Other port in use", bg), card_b.crop((0, 142 * SCALE, PHONE_W, cut))], bg)

    results["04-offer-widget"] = load(raw, f"as-board-offerWidget-{a}")
    results["05-offer-live-activity"] = load(raw, f"as-board-offerLive-{a}")
    results["06-accept-offers"] = load(raw, f"as-06-accept-offers-{a}")
    results["07-charging"] = load(raw, f"as-board-charging-{a}")

    # Review of #173: the expanded island as ActivityKit draws it (its top), over the fixture's layout.
    real = raw / f"as-08-island-real-{a}.png"
    if real.exists():
        island = load(raw, f"as-08-island-real-{a}").crop((0, 0, PHONE_W, 300 * SCALE))
        fixture = load(raw, f"as-08-island-fixture-{a}")
        fixture = fixture.crop((0, 0, min(fixture.width, PHONE_W), 190 * SCALE))
        bg = (24, 24, 26)
        extras = {"08-island-expanded": stack([band("ActivityKit, long-pressed open", bg), island,
                                              band("Fixture layout (160 pt cap)", bg), fixture], bg)}
        board = load(raw, f"as-09-zero-included-{a}")
        extras["09-zero-included"] = board.crop((0, 0, PHONE_W, 330 * SCALE))
        for name, im in extras.items():
            im.save(out / f"{name}-{a}.png")

    for name, im in results.items():
        im.save(out / f"{name}-{a}.png")
    return results


CAPTIONS = [
    ("01-settings-row", "1 · Settings: Avoid shared chargers"),
    ("02-excluded-page", "2 · Excluded chargers, switch on"),
    ("03-offer-card", "3 · Offer on the ChargePoint card"),
    ("04-offer-widget", "4 · Offer on the widget"),
    ("05-offer-live-activity", "5 · Offer on the Live Activity"),
    ("06-accept-offers", "6 · Accept offers: Full speed only"),
    ("07-charging", "7 · While charging"),
]


def overview(light, out):
    col = 600
    gap = 40
    margin = 48
    title_h = 150
    cap_h = 70
    scaled = {k: v.resize((col, round(v.height * col / v.width)), Image.LANCZOS) for k, v in light.items()}
    height = title_h + cap_h + max(im.height for im in scaled.values()) + margin
    width = margin * 2 + col * len(CAPTIONS) + gap * (len(CAPTIONS) - 1)
    bg = (24, 24, 26)
    sheet = Image.new("RGB", (width, height), bg)
    draw = ImageDraw.Draw(sheet)
    draw.text((margin, 40), "Avoid shared chargers + other port speed · BUILT (light)", font=font(14, "Bold"), fill=(242, 242, 247))
    draw.text((margin, 98), "The shipped views, drawn from the brain's own JSON read back by the app. Dark versions alongside in this folder.",
              font=font(8.5, "Regular"), fill=(174, 174, 178))
    x = margin
    for key, caption in CAPTIONS:
        draw.text((x, title_h + 10), caption, font=font(9, "Semibold"), fill=(242, 242, 247))
        sheet.paste(scaled[key], (x, title_h + cap_h))
        x += col + gap
    sheet.save(out / "00-overview.png")


def built_vs_mock(out, mock):
    """Each screen in a row: mock light, built light, mock dark, built dark, all one width."""
    col, gap, margin, title_h, cap_h, row_gap = 520, 24, 48, 150, 60, 50
    bg = (24, 24, 26)
    rows = []
    for key, caption in CAPTIONS:
        ims = []
        for a in ("light", "dark"):
            for src in (mock, out):
                im = Image.open(src / f"{key}-{a}.png").convert("RGB")
                ims.append(im.resize((col, round(im.height * col / im.width)), Image.LANCZOS))
        rows.append((caption, ims))
    width = margin * 2 + col * 4 + gap * 3
    height = title_h + sum(cap_h + max(i.height for i in ims) + row_gap for _, ims in rows) + margin
    sheet = Image.new("RGB", (width, height), bg)
    draw = ImageDraw.Draw(sheet)
    draw.text((margin, 40), "Avoid shared chargers · approved MOCK vs BUILT", font=font(14, "Bold"), fill=(242, 242, 247))
    draw.text((margin, 98), "Per row: mock light · built light · mock dark · built dark", font=font(8.5, "Regular"),
              fill=(174, 174, 178))
    y = title_h
    for caption, ims in rows:
        labels = ["MOCK light", "BUILT light", "MOCK dark", "BUILT dark"]
        for i, im in enumerate(ims):
            x = margin + i * (col + gap)
            draw.text((x, y + 8), f"{caption} · {labels[i]}" if i == 0 else labels[i], font=font(7, "Semibold"),
                      fill=(242, 242, 247))
            sheet.paste(im, (x, y + cap_h))
        y += cap_h + max(i.height for i in ims) + row_gap
    sheet.save(out / "00-built-vs-mock.png")


def main():
    raw, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    light = compose(raw, out, "light")
    compose(raw, out, "dark")
    overview(light, out)
    if len(sys.argv) > 3:
        built_vs_mock(out, Path(sys.argv[3]))


if __name__ == "__main__":
    main()
