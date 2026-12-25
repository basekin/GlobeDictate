"""Rasterize Natural Earth land polygons into Resources/land_mask.png.

Source: Natural Earth 1:110m land, https://www.naturalearthdata.com
(public domain, no attribution required), fetched as GeoJSON from the
natural-earth-vector repository.

The output is an equirectangular 8-bit grayscale PNG, white = land:
row 0 is 90N, column 0 is 180W, one degree per pixel by default.

Needs Pillow; use a throwaway environment:

    tmp=$(mktemp -d)
    python3 -m venv "$tmp/venv" && "$tmp/venv/bin/pip" install pillow
    "$tmp/venv/bin/python" -I scripts/make_land_mask.py --geojson "$tmp/land.geojson"
"""

import argparse
import json
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw

URL = (
    "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/"
    "master/geojson/ne_110m_land.geojson"
)
WIDTH, HEIGHT = 360, 180
SUPERSAMPLE = 8
DEFAULT_OUTPUT = Path(__file__).resolve().parent.parent / "Resources" / "land_mask.png"


def polygons(geojson):
    """Yield each polygon as a list of rings: the outline, then any holes."""
    for feature in geojson["features"]:
        geometry = feature["geometry"]
        if geometry["type"] == "Polygon":
            yield geometry["coordinates"]
        elif geometry["type"] == "MultiPolygon":
            yield from geometry["coordinates"]
        else:
            raise ValueError(f"unexpected geometry type: {geometry['type']}")


def rasterize(geojson):
    scale = WIDTH * SUPERSAMPLE / 360
    image = Image.new("L", (WIDTH * SUPERSAMPLE, HEIGHT * SUPERSAMPLE), 0)
    draw = ImageDraw.Draw(image)
    for outline, *holes in polygons(geojson):
        for ring, value in [(outline, 255), *((hole, 0) for hole in holes)]:
            draw.polygon(
                [((lon + 180) * scale, (90 - lat) * scale) for lon, lat, *_ in ring],
                fill=value,
            )
    # A pixel is land when at least half of its area is.
    small = image.resize((WIDTH, HEIGHT), Image.Resampling.BOX)
    return small.point(lambda v: 255 if v >= 128 else 0)


def main():
    parser = argparse.ArgumentParser(description="Build the land mask PNG.")
    parser.add_argument(
        "--geojson",
        type=Path,
        required=True,
        help="land GeoJSON; downloaded to this path if it does not exist",
    )
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    if not args.geojson.exists():
        subprocess.run(["curl", "-fsSL", "-o", str(args.geojson), URL], check=True)
    geojson = json.loads(args.geojson.read_text(encoding="utf-8"))
    rasterize(geojson).save(args.output, optimize=True)
    print(f"wrote {args.output}")


if __name__ == "__main__":
    main()
