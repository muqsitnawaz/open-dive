#!/usr/bin/env python3
"""Draw grounding predicted points on a screenshot.

Uses exactly three colors, one per target, cycling in order:
red, green, blue. Coordinates are normalized 0-1000, matching
grounding.py output.

Example:
  python3 experiments/visualize.py experiments/screenshot-exp2.jpg \
      experiments/annotated-exp2.jpg \
      --point 858,185,"Star predicted" \
      --point 506,134,"Wiki predicted"
"""
import argparse
import sys

try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit("Pillow is required: pip install Pillow")

# Exactly three colors. Do not add more.
COLORS = ["#FF3B30", "#34C759", "#007AFF"]  # red, green, blue


def parse_point(text):
    parts = text.split(",", 2)
    if len(parts) < 2:
        raise argparse.ArgumentTypeError("point must be x,y[,label]")
    x, y = float(parts[0]), float(parts[1])
    label = parts[2] if len(parts) == 3 else ""
    if not (0 <= x <= 1000 and 0 <= y <= 1000):
        raise argparse.ArgumentTypeError("x and y must be 0-1000")
    return x, y, label


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("screenshot")
    parser.add_argument("output")
    parser.add_argument("--point", action="append", required=True,
                        type=parse_point, dest="points",
                        help="x,y[,label] in normalized 0-1000 coords")
    args = parser.parse_args()

    image = Image.open(args.screenshot).convert("RGB")
    draw = ImageDraw.Draw(image)
    width, height = image.size
    radius = max(8, width // 120)

    for index, (x_norm, y_norm, label) in enumerate(args.points):
        color = COLORS[index % len(COLORS)]
        x = x_norm / 1000 * width
        y = y_norm / 1000 * height
        draw.ellipse([x - radius, y - radius, x + radius, y + radius],
                     outline=color, width=4)
        draw.line([x - radius * 1.6, y, x + radius * 1.6, y],
                  fill=color, width=3)
        draw.line([x, y - radius * 1.6, x, y + radius * 1.6],
                  fill=color, width=3)
        if label:
            draw.text((x + radius + 6, y - radius), label, fill=color)

    image.save(args.output)
    print(f"wrote {args.output} with {len(args.points)} point(s), "
          f"colors used: {COLORS[:min(len(args.points), 3)]}")


if __name__ == "__main__":
    main()
