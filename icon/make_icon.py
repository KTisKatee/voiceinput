"""Render icon/VoiceInput.svg into VoiceInput.icns at the repo root.

Usage (macOS 14 or later, from the repo root or anywhere):

    .venv/bin/python icon/make_icon.py

The PNGs go to VoiceInput.iconset/ (git-ignored). Each iconset size (16/32/128/256/512 and their @2x) is drawn straight from the
SVG into a transparent bitmap with AppKit, which loads SVG natively from
macOS 14. AppKit ignores SVG filters, so the one feDropShadow in the SVG is
read from the file and drawn with NSShadow instead. Quick Look (qlmanage) is
not used: it renders on a white background.
"""
import os
import subprocess
import sys
import xml.etree.ElementTree as ET

from AppKit import (
    NSBitmapImageRep, NSColor, NSColorSpace, NSCompositingOperationSourceOver,
    NSGraphicsContext, NSImage, NSMakeRect, NSRectFill, NSShadow,
)

HERE = os.path.dirname(os.path.abspath(__file__))
SVG = os.path.join(HERE, "VoiceInput.svg")
REPO = os.path.dirname(HERE)
ICNS = os.path.join(REPO, "VoiceInput.icns")
# Intermediate PNGs; git-ignored, overwritten on each run.
ICONSET_DIR = os.path.join(REPO, "VoiceInput.iconset")

# (file name in the .iconset, pixel size)
ICONSET = [
    (f"icon_{pt}x{pt}{suffix}.png", pt * scale)
    for pt in (16, 32, 128, 256, 512)
    for suffix, scale in (("", 1), ("@2x", 2))
]

SVG_NS = "{http://www.w3.org/2000/svg}"


def svg_info(path):
    """Return (viewBox width, drop shadow dict or None) from the SVG."""
    root = ET.parse(path).getroot()
    vb_width = float(root.get("viewBox").split()[2])
    shadows = root.findall(f".//{SVG_NS}feDropShadow")
    if len(shadows) > 1:
        sys.exit("make_icon: more than one feDropShadow; only one is supported")
    shadow = None
    if shadows:
        s = shadows[0]
        shadow = {
            "dx": float(s.get("dx", "2")),
            "dy": float(s.get("dy", "2")),
            "std": float(s.get("stdDeviation", "2")),
            "color": s.get("flood-color", "#000000"),
            "opacity": float(s.get("flood-opacity", "1")),
        }
    return vb_width, shadow


def hex_color(value, alpha):
    v = value.lstrip("#")
    if len(v) == 3:
        v = "".join(c * 2 for c in v)
    r, g, b = (int(v[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return NSColor.colorWithSRGBRed_green_blue_alpha_(r, g, b, alpha)


def render(image, size, vb_width, shadow):
    """Draw the SVG image into a size x size transparent sRGB bitmap."""
    rep = NSBitmapImageRep.alloc().initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel_(
        None, size, size, 8, 4, True, False, "NSDeviceRGBColorSpace", 0, 0
    )
    rep = rep.bitmapImageRepByRetaggingWithColorSpace_(NSColorSpace.sRGBColorSpace())
    ctx = NSGraphicsContext.graphicsContextWithBitmapImageRep_(rep)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.setCurrentContext_(ctx)
    NSColor.clearColor().set()
    NSRectFill(NSMakeRect(0, 0, size, size))
    if shadow:
        k = size / vb_width
        sh = NSShadow.alloc().init()
        # SVG y points down, AppKit y points up.
        sh.setShadowOffset_((shadow["dx"] * k, -shadow["dy"] * k))
        # A Core Graphics blur radius is about twice the Gaussian sigma.
        sh.setShadowBlurRadius_(2 * shadow["std"] * k)
        sh.setShadowColor_(hex_color(shadow["color"], shadow["opacity"]))
        sh.set()
    # The whole image is drawn in one operation, so the shadow follows its
    # silhouette (the rounded square), as the SVG filter does.
    image.drawInRect_fromRect_operation_fraction_(
        NSMakeRect(0, 0, size, size), NSMakeRect(0, 0, 0, 0),
        NSCompositingOperationSourceOver, 1.0,
    )
    NSGraphicsContext.restoreGraphicsState()
    return rep


def main():
    image = NSImage.alloc().initWithContentsOfFile_(SVG)
    if image is None or not image.isValid():
        sys.exit("make_icon: AppKit could not load the SVG (needs macOS 14 or later)")
    vb_width, shadow = svg_info(SVG)

    os.makedirs(ICONSET_DIR, exist_ok=True)
    for name, size in ICONSET:
        png = render(image, size, vb_width, shadow).representationUsingType_properties_(4, None)  # 4 = PNG
        if not png.writeToFile_atomically_(os.path.join(ICONSET_DIR, name), True):
            sys.exit(f"make_icon: could not write {name}")
    subprocess.run(["iconutil", "-c", "icns", ICONSET_DIR, "-o", ICNS], check=True)
    print(f"wrote {ICNS}")


if __name__ == "__main__":
    main()
