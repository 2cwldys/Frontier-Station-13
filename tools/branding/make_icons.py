"""Client branding for the OpenDream client packages.

    python tools/branding/make_icons.py                    regenerate everything below
    python tools/branding/make_icons.py <logo> <out_dir>   another logo or destination

From tools/branding/logo.png it writes:
    tools/branding/generated/FS13/icon/icon-16x16.png ... icon-256x256.png   window / taskbar icons
    tools/branding/generated/FS13/logo.png                                   loading-screen logo
    tools/branding/generated/manifest.yml                                    (copy of manifest.yml)
    tools/branding/fs13.ico                                                  FS13.Login's own icon

generated/ is committed and laid out like the client's Resources folder, so the
packaging scripts (make-client-package, export-opendream) just copy it over the
client's Resources; they do not need Python. Run this script only after
replacing logo.png with a new logo (square, 256 px or larger, transparent
background), then commit the results. Needs Pillow (pip install pillow).
"""
import os
import shutil
import sys

try:
    from PIL import Image
except ImportError:
    sys.exit("make_icons.py needs Pillow: pip install pillow")

SIZES = (16, 24, 32, 48, 64, 128, 256)
HERE = os.path.dirname(os.path.abspath(__file__))


def square(image):
    """Pads a non-square image onto a transparent square canvas instead of stretching it."""
    image = image.convert("RGBA")
    side = max(image.size)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(image, ((side - image.width) // 2, (side - image.height) // 2))
    return canvas


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    source = args[0] if len(args) > 0 else os.path.join(HERE, "logo.png")
    out = args[1] if len(args) > 1 else os.path.join(HERE, "generated")
    ico = os.path.join(HERE, "fs13.ico") if len(args) < 2 else None

    logo = square(Image.open(source))
    icon_dir = os.path.join(out, "FS13", "icon")
    os.makedirs(icon_dir, exist_ok=True)
    for size in SIZES:
        logo.resize((size, size), Image.LANCZOS).save(os.path.join(icon_dir, f"icon-{size}x{size}.png"))
    logo.resize((256, 256), Image.LANCZOS).save(os.path.join(out, "FS13", "logo.png"))
    shutil.copyfile(os.path.join(HERE, "manifest.yml"), os.path.join(out, "manifest.yml"))
    print(f"branding written to {out}: FS13/icon ({len(SIZES)} sizes), FS13/logo.png, manifest.yml")

    if ico:
        logo.resize((256, 256), Image.LANCZOS).save(ico, format="ICO", sizes=[(s, s) for s in SIZES])
        print(f"icon written to {ico}")


if __name__ == "__main__":
    main(sys.argv)
