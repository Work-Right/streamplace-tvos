#!/usr/bin/env python3
"""Generate the app icon asset catalogs from the Oxbow mark.

Writes Apps/TV/Assets.xcassets (tvOS layered brand assets + top shelf) and
Apps/Companion/Assets.xcassets (iOS single-size AppIcon, with
dark and tinted versions). Needs rsvg-convert.
Run: python3 -I scripts/make-icons.py
"""
import json, os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The palette and the mark also live in Apps/Shared/Brand.swift; change both together.
PINK, SKY = "#FF5FA2", "#4FC3FF"
LINK_LIGHT = "#00629B"  # SKY, darkened to be readable as text in light mode
BG_TOP, BG_BOTTOM = "#3A1140", "#12061A"
# The mark in a 100x100 box: a river running past the lake it left behind.
RIVER = "M5 89C20 78 32 97 50 88C68 79 80 98 95 87"
LAKE = "M31.34 64.76A31 31 0 1 1 68.66 64.76"
PLAY = "M42.6 27.4L61.5 40L42.6 52.6Z"


def background(w, h):
    return (f'<defs><linearGradient id="g" x1="0" y1="0" x2="0.4" y2="1">'
            f'<stop offset="0" stop-color="{BG_TOP}"/><stop offset="1" stop-color="{BG_BOTTOM}"/>'
            f'</linearGradient></defs><rect width="{w}" height="{h}" fill="url(#g)"/>')


def mark(w, h, frac, dx=0.0, lake=PINK, river=SKY):
    size = min(w, h) * frac
    x = (w - size) / 2 + dx * w
    y = (h - size) / 2
    return (f'<g transform="translate({x:.2f} {y:.2f}) scale({size / 100:.4f})" fill="none" stroke-linecap="round" stroke-linejoin="round">'
            f'<path d="{RIVER}" stroke="{river}" stroke-width="10"/>'
            f'<path d="{LAKE}" stroke="{lake}" stroke-width="14"/>'
            f'<path d="{PLAY}" fill="{lake}" stroke="{lake}" stroke-width="6.3"/></g>')


def wordmark(w, h, size_frac, x_frac):
    fs = h * size_frac
    return (f'<text x="{w * x_frac:.1f}" y="{h / 2 + fs * 0.35:.1f}" font-family="SF Pro Display, Helvetica Neue, Helvetica, Arial"'
            f' font-weight="700" font-size="{fs:.1f}" fill="#FFFFFF">Oxbow</text>')


def render(svg_body, w, h, out):
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">{svg_body}</svg>'
    with tempfile.NamedTemporaryFile("w", suffix=".svg", delete=False) as f:
        f.write(svg)
    try:
        subprocess.run(["rsvg-convert", "-w", str(w), "-h", str(h), "-b", "none", "-o", out, f.name], check=True)
    finally:
        os.unlink(f.name)


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)
        f.write("\n")


INFO = {"author": "xcode", "version": 1}


def image_set(dirpath, idiom, sizes, body):
    """sizes: list of (scale, w, h)."""
    images = []
    os.makedirs(dirpath, exist_ok=True)
    for scale, w, h in sizes:
        name = f"{os.path.basename(dirpath).split('.')[0].replace(' ', '')}@{scale}x.png"
        render(body(w, h), w, h, os.path.join(dirpath, name))
        images.append({"filename": name, "idiom": idiom, "scale": f"{scale}x"})
    write_json(os.path.join(dirpath, "Contents.json"), {"images": images, "info": INFO})


def layered_icon(stack_dir, sizes):
    """tvOS image stack: an opaque back layer and a front layer with the mark (parallax)."""
    # Listed front-to-back; the last (back) layer must be fully opaque.
    layers = [("Front", lambda w, h: mark(w, h, 0.66)),
              ("Back", lambda w, h: background(w, h))]
    write_json(os.path.join(stack_dir, "Contents.json"),
               {"info": INFO, "layers": [{"filename": f"{n}.imagestacklayer"} for n, _ in layers]})
    for name, body in layers:
        layer = os.path.join(stack_dir, f"{name}.imagestacklayer")
        write_json(os.path.join(layer, "Contents.json"), {"info": INFO})
        image_set(os.path.join(layer, "Content.imageset"), "tv", sizes, body)


def tv():
    cat = os.path.join(ROOT, "Apps/TV/Assets.xcassets")
    shutil.rmtree(os.path.join(cat, "App Icon & Top Shelf Image.brandassets"), ignore_errors=True)
    write_json(os.path.join(cat, "Contents.json"), {"info": INFO})
    brand = os.path.join(cat, "App Icon & Top Shelf Image.brandassets")
    layered_icon(os.path.join(brand, "App Icon.imagestack"), [(1, 400, 240), (2, 800, 480)])
    layered_icon(os.path.join(brand, "App Icon - App Store.imagestack"), [(1, 1280, 768)])

    def shelf(w, h):
        return background(w, h) + mark(w, h, 0.42, dx=-0.5 + (h * 0.42 / 2 + h * 0.3) / w) + wordmark(w, h, 0.2, (h * 0.3 + h * 0.42 + h * 0.15) / w)

    image_set(os.path.join(brand, "Top Shelf Image.imageset"), "tv", [(1, 1920, 720), (2, 3840, 1440)], shelf)
    image_set(os.path.join(brand, "Top Shelf Image Wide.imageset"), "tv", [(1, 2320, 720), (2, 4640, 1440)], shelf)
    write_json(os.path.join(brand, "Contents.json"), {"info": INFO, "assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ]})
    accent(cat, light=SKY)


def ios():
    cat = os.path.join(ROOT, "Apps/Companion/Assets.xcassets")
    icon = os.path.join(cat, "AppIcon.appiconset")
    shutil.rmtree(icon, ignore_errors=True)
    write_json(os.path.join(cat, "Contents.json"), {"info": INFO})
    os.makedirs(icon)
    # Dark is transparent (iOS supplies the backdrop); tinted is greyscale, which iOS colours.
    versions = [
        ("AppIcon.png", None, background(1024, 1024) + mark(1024, 1024, 0.64)),
        ("AppIcon-Dark.png", "dark", mark(1024, 1024, 0.64)),
        ("AppIcon-Tinted.png", "tinted",
         '<rect width="1024" height="1024" fill="#000"/>' + mark(1024, 1024, 0.64, lake="#FFFFFF", river="#A6A6A6")),
    ]
    images = []
    for name, appearance, body in versions:
        render(body, 1024, 1024, os.path.join(icon, name))
        image = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        if appearance:
            image["appearances"] = [{"appearance": "luminosity", "value": appearance}]
        images.append(image)
    write_json(os.path.join(icon, "Contents.json"), {"images": images, "info": INFO})
    accent(cat, light=LINK_LIGHT, dark=SKY)


def accent(cat, light, dark=None):
    """The app-wide tint (`Brand.link`), for system UI that doesn't see SwiftUI's `.tint`."""
    def color(value):
        r, g, b = (int(value[i:i + 2], 16) / 255 for i in (1, 3, 5))
        return {"color-space": "srgb", "components": {"red": f"{r:.3f}", "green": f"{g:.3f}", "blue": f"{b:.3f}", "alpha": "1.000"}}

    colors = [{"idiom": "universal", "color": color(light)}]
    if dark:
        colors.append({"idiom": "universal", "color": color(dark), "appearances": [{"appearance": "luminosity", "value": "dark"}]})
    write_json(os.path.join(cat, "AccentColor.colorset", "Contents.json"), {"colors": colors, "info": INFO})


if __name__ == "__main__":
    if not shutil.which("rsvg-convert"):
        sys.exit("rsvg-convert not found (brew install librsvg)")
    tv()
    ios()
    print("wrote Apps/TV/Assets.xcassets and Apps/Companion/Assets.xcassets")
