"""Client branding for the OpenDream client packages.

    python tools/branding/make_icons.py                     regenerate everything below
    python tools/branding/make_icons.py --icon <png> --logo <png> --out <dir>

Sources:
    icons/ss13_64.png           the game's window icon, the same file the BYOND client
                                uses (interface/skin.dmf, main window "icon")
    tools/branding/logo.png     the picture on the client's loading screen

It writes:
    tools/branding/generated/FS13/icon/icon-16x16.png ... icon-256x256.png   window / taskbar icons
    tools/branding/generated/FS13/logo.png                                   loading-screen picture
    tools/branding/generated/manifest.yml                                    (copy of manifest.yml)
    tools/branding/fs13.ico                                                  FS13.Login's own icon

generated/ is committed and laid out like the client's Resources folder, so the
packaging scripts (make-client-package, export-opendream) only copy it over the
client's Resources and need no Python. Run this script after changing either
source, then commit the results. Needs Pillow (pip install pillow).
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
REPO = os.path.dirname(os.path.dirname(HERE))


def option(argv, name, default):
    return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default


def square(image):
    """Pads a non-square image onto a transparent square canvas instead of stretching it."""
    image = image.convert("RGBA")
    side = max(image.size)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(image, ((side - image.width) // 2, (side - image.height) // 2))
    return canvas


def scaled(image, size):
    """Exact multiples of a small pixel-art source stay sharp; everything else is resampled smoothly."""
    if size >= image.width and size % image.width == 0:
        return image.resize((size, size), Image.NEAREST)
    return image.resize((size, size), Image.LANCZOS)


def main(argv):
    icon_source = option(argv, "--icon", os.path.join(REPO, "icons", "ss13_64.png"))
    logo_source = option(argv, "--logo", os.path.join(HERE, "logo.png"))
    out = option(argv, "--out", os.path.join(HERE, "generated"))
    ico = os.path.join(HERE, "fs13.ico")

    icon = square(Image.open(icon_source))
    icon_dir = os.path.join(out, "FS13", "icon")
    os.makedirs(icon_dir, exist_ok=True)
    for size in SIZES:
        scaled(icon, size).save(os.path.join(icon_dir, f"icon-{size}x{size}.png"))

    logo = square(Image.open(logo_source))
    scaled(logo, 256).save(os.path.join(out, "FS13", "logo.png"))
    shutil.copyfile(os.path.join(HERE, "manifest.yml"), os.path.join(out, "manifest.yml"))
    print(f"branding written to {out}: window icons from {os.path.relpath(icon_source, REPO)}, "
          f"loading picture from {os.path.relpath(logo_source, REPO)}")

    images = [scaled(icon, s) for s in SIZES]
    images[-1].save(ico, format="ICO", sizes=[(s, s) for s in SIZES], append_images=images[:-1])
    print(f"icon written to {os.path.relpath(ico, REPO)}")


if __name__ == "__main__":
    main(sys.argv)
