"""Client branding for the OpenDream client packages.

    python tools/branding/make_icons.py <logo.png> <Resources dir> [--ico <file.ico>]

Writes, under <Resources dir>:
    FS13/icon/icon-16x16.png ... icon-256x256.png   the window / taskbar icon set
    FS13/logo.png                                   the loading-screen logo
and copies tools/branding/manifest.yml over <Resources dir>/manifest.yml, which
is what makes the engine use them (windowIconSet, splashLogo, defaultWindowTitle).
With --ico it also writes a multi-size .ico (the FS13.Login executable's icon).

The source is tools/branding/logo.png: replace that file with the real Frontier
Station 13 logo (square, 256 px or larger, transparent background) and every
package built afterwards carries it. Needs Pillow (pip install pillow).
"""
import os
import shutil
import sys

try:
    from PIL import Image
except ImportError:
    sys.exit("make_icons.py needs Pillow: pip install pillow")

SIZES = (16, 24, 32, 48, 64, 128, 256)


def square(image):
    """Pads a non-square image onto a transparent square canvas instead of stretching it."""
    image = image.convert("RGBA")
    side = max(image.size)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(image, ((side - image.width) // 2, (side - image.height) // 2))
    return canvas


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    source, resources = argv[1], argv[2]
    ico = argv[argv.index("--ico") + 1] if "--ico" in argv else None
    here = os.path.dirname(os.path.abspath(__file__))

    logo = square(Image.open(source))
    icon_dir = os.path.join(resources, "FS13", "icon")
    os.makedirs(icon_dir, exist_ok=True)
    for size in SIZES:
        logo.resize((size, size), Image.LANCZOS).save(os.path.join(icon_dir, f"icon-{size}x{size}.png"))
    logo.resize((256, 256), Image.LANCZOS).save(os.path.join(resources, "FS13", "logo.png"))
    shutil.copyfile(os.path.join(here, "manifest.yml"), os.path.join(resources, "manifest.yml"))
    print(f"branding written to {resources}: FS13/icon ({len(SIZES)} sizes), FS13/logo.png, manifest.yml")

    if ico:
        os.makedirs(os.path.dirname(os.path.abspath(ico)), exist_ok=True)
        logo.resize((256, 256), Image.LANCZOS).save(ico, format="ICO", sizes=[(s, s) for s in SIZES])
        print(f"icon written to {ico}")


if __name__ == "__main__":
    main(sys.argv)
