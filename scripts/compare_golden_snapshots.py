#!/usr/bin/env python3
"""Compare two non-interlaced 8-bit RGB/RGBA PNG screenshots without resizing."""

import argparse
import json
import pathlib
import struct
import sys
import zlib

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
MATCHING_ENVIRONMENT = ("osBuild", "xcodeVersion", "scale", "appearance", "locale", "timezone")


def _paeth(left, above, upper_left):
    estimate = left + above - upper_left
    distances = (abs(estimate - left), abs(estimate - above), abs(estimate - upper_left))
    return (left, above, upper_left)[distances.index(min(distances))]


def read_png(path):
    data = pathlib.Path(path).read_bytes()
    if not data.startswith(PNG_SIGNATURE):
        raise ValueError(f"not a PNG: {path}")

    offset = len(PNG_SIGNATURE)
    compressed = bytearray()
    width = height = color_type = bit_depth = interlace = None
    while offset < len(data):
        if offset + 8 > len(data):
            raise ValueError("truncated PNG chunk header")
        length = struct.unpack_from(">I", data, offset)[0]
        if offset + 12 + length > len(data):
            raise ValueError("truncated PNG chunk")
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        stored_crc = struct.unpack_from(">I", data, offset + 8 + length)[0]
        if zlib.crc32(kind + payload) & 0xFFFFFFFF != stored_crc:
            raise ValueError(f"corrupt PNG chunk {kind.decode('ascii', errors='replace')}")
        offset += 12 + length
        if kind == b"IHDR":
            width, height, bit_depth, color_type, compression, filtering, interlace = struct.unpack(">IIBBBBB", payload)
            if compression != 0 or filtering != 0 or interlace != 0:
                raise ValueError("PNG must use standard compression/filtering and no interlace")
            if bit_depth != 8 or color_type not in (2, 6):
                raise ValueError("PNG must be 8-bit RGB or RGBA")
        elif kind == b"IDAT":
            compressed.extend(payload)
        elif kind == b"IEND":
            break

    if not width or not height:
        raise ValueError("PNG has no image header")

    channels = 3 if color_type == 2 else 4
    row_bytes = width * channels
    raw = zlib.decompress(compressed)
    expected = height * (row_bytes + 1)
    if len(raw) != expected:
        raise ValueError(f"PNG scanline data has {len(raw)} bytes; expected {expected}")

    pixels = bytearray(height * row_bytes)
    source_offset = 0
    for row in range(height):
        filter_type = raw[source_offset]
        source_offset += 1
        encoded = raw[source_offset:source_offset + row_bytes]
        source_offset += row_bytes
        destination_offset = row * row_bytes
        for index, value in enumerate(encoded):
            left = pixels[destination_offset + index - channels] if index >= channels else 0
            above = pixels[destination_offset + index - row_bytes] if row else 0
            upper_left = pixels[destination_offset + index - row_bytes - channels] if row and index >= channels else 0
            if filter_type == 1:
                value = (value + left) & 255
            elif filter_type == 2:
                value = (value + above) & 255
            elif filter_type == 3:
                value = (value + ((left + above) // 2)) & 255
            elif filter_type == 4:
                value = (value + _paeth(left, above, upper_left)) & 255
            elif filter_type != 0:
                raise ValueError(f"unsupported PNG row filter {filter_type}")
            pixels[destination_offset + index] = value

    if channels == 3:
        return width, height, bytes(pixels)
    rgb = bytearray(width * height * 3)
    for source in range(0, len(pixels), 4):
        target = (source // 4) * 3
        rgb[target:target + 3] = pixels[source:source + 3]
    return width, height, bytes(rgb)


def write_rgb_png(path, width, height, pixels):
    def chunk(kind, payload):
        body = kind + payload
        return struct.pack(">I", len(payload)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + pixels[row * width * 3:(row + 1) * width * 3] for row in range(height))
    png = PNG_SIGNATURE
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, level=9))
    png += chunk(b"IEND", b"")
    output = pathlib.Path(path)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(png)


def compare(baseline_path, current_path, baseline_metadata, current_metadata, diff_path,
            channel_tolerance=12, max_changed_percent=0.5):
    result = {
        "baseline": str(baseline_path),
        "current": str(current_path),
        "channelTolerance": channel_tolerance,
        "maxChangedPercent": max_changed_percent,
    }
    for key in MATCHING_ENVIRONMENT:
        baseline_value = baseline_metadata.get(key)
        current_value = current_metadata.get(key)
        if baseline_value is None or current_value is None:
            result.update(status="unavailable", reason=f"missing environment metadata: {key}")
            return result
        if baseline_value != current_value:
            result.update(
                status="unavailable",
                reason=f"environment mismatch: {key}",
                baselineEnvironment=baseline_value,
                currentEnvironment=current_value,
            )
            return result

    base_width, base_height, base_pixels = read_png(baseline_path)
    current_width, current_height, current_pixels = read_png(current_path)
    result["baselineDimensions"] = [base_width, base_height]
    result["currentDimensions"] = [current_width, current_height]
    if (base_width, base_height) != (current_width, current_height):
        result.update(status="failed", reason="image dimensions differ")
        return result

    diff_pixels = bytearray(len(base_pixels))
    changed = 0
    for offset in range(0, len(base_pixels), 3):
        channels = [abs(base_pixels[offset + c] - current_pixels[offset + c]) for c in range(3)]
        if any(channel > channel_tolerance for channel in channels):
            changed += 1
            diff_pixels[offset:offset + 3] = bytes((255, 0, 0))
        else:
            intensity = max(channels)
            diff_pixels[offset:offset + 3] = bytes((intensity, intensity, intensity))

    pixel_count = base_width * base_height
    changed_percent = changed * 100 / pixel_count
    write_rgb_png(diff_path, base_width, base_height, bytes(diff_pixels))
    result.update(
        status="passed" if changed_percent <= max_changed_percent else "failed",
        changedPixels=changed,
        totalPixels=pixel_count,
        changedPercent=round(changed_percent, 6),
        differenceImage=str(diff_path),
    )
    if result["status"] == "failed":
        result["reason"] = "changed pixel percentage exceeds threshold"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--current", required=True)
    parser.add_argument("--baseline-metadata", required=True)
    parser.add_argument("--current-metadata", required=True)
    parser.add_argument("--difference", required=True)
    parser.add_argument("--report", help="Optional JSON comparison report")
    parser.add_argument("--channel-tolerance", type=int, default=12)
    parser.add_argument("--max-changed-percent", type=float, default=0.5)
    args = parser.parse_args()

    try:
        baseline_metadata = json.loads(pathlib.Path(args.baseline_metadata).read_text())
        current_metadata = json.loads(pathlib.Path(args.current_metadata).read_text())
        result = compare(
            args.baseline, args.current, baseline_metadata, current_metadata, args.difference,
            args.channel_tolerance, args.max_changed_percent,
        )
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1

    encoded = json.dumps(result, indent=2, sort_keys=True) + "\n"
    if args.report:
        pathlib.Path(args.report).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(args.report).write_text(encoded)
    print(encoded, end="")
    return {"passed": 0, "failed": 1, "unavailable": 2}[result["status"]]


if __name__ == "__main__":
    raise SystemExit(main())
