import importlib.util
import json
import pathlib
import tempfile
import unittest
import zlib
import struct

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "compare_golden_snapshots.py"
SPEC = importlib.util.spec_from_file_location("compare_golden_snapshots", SCRIPT)
compare_snapshots = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(compare_snapshots)


ENVIRONMENT = {
    "osBuild": "25F80",
    "xcodeVersion": "17F42",
    "scale": 2,
    "appearance": "dark",
    "locale": "en_US",
    "timezone": "UTC",
}


def write_test_png(path, width, height, pixels):
    def chunk(kind, payload):
        value = kind + payload
        return struct.pack(">I", len(payload)) + value + struct.pack(">I", zlib.crc32(value) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + pixels[row * width * 3:(row + 1) * width * 3] for row in range(height))
    image = b"\x89PNG\r\n\x1a\n"
    image += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    image += chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    pathlib.Path(path).write_bytes(image)


class GoldenSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.baseline = self.root / "baseline.png"
        self.current = self.root / "current.png"
        self.difference = self.root / "difference.png"
        self.pixels = bytes((20, 30, 40) * 16)
        write_test_png(self.baseline, 4, 4, self.pixels)

    def tearDown(self):
        self.temp.cleanup()

    def compare(self, current_pixels=None, width=4, height=4, metadata=None):
        write_test_png(self.current, width, height, current_pixels if current_pixels is not None else self.pixels)
        return compare_snapshots.compare(
            self.baseline, self.current, ENVIRONMENT, metadata or ENVIRONMENT, self.difference
        )

    def test_identical_images_pass(self):
        self.assertEqual(self.compare()["status"], "passed")

    def test_small_channel_noise_within_tolerance_passes(self):
        pixels = bytearray(self.pixels)
        pixels[0] += 12
        self.assertEqual(self.compare(bytes(pixels))["changedPixels"], 0)

    def test_moved_control_pixels_fail_and_write_difference_image(self):
        pixels = bytearray(self.pixels)
        pixels[0:3] = bytes((255, 255, 255))
        result = self.compare(bytes(pixels))
        self.assertEqual(result["status"], "failed")
        self.assertEqual(result["changedPixels"], 1)
        self.assertTrue(self.difference.exists())

    def test_dimension_mismatch_fails(self):
        result = self.compare(width=5, height=4, current_pixels=bytes((20, 30, 40) * 20))
        self.assertEqual(result["status"], "failed")
        self.assertEqual(result["reason"], "image dimensions differ")

    def test_environment_mismatch_is_unavailable(self):
        metadata = dict(ENVIRONMENT, osBuild="different-build")
        result = self.compare(metadata=metadata)
        self.assertEqual(result["status"], "unavailable")
        self.assertEqual(result["reason"], "environment mismatch: osBuild")

    def test_metadata_is_required(self):
        metadata = dict(ENVIRONMENT)
        del metadata["locale"]
        result = self.compare(metadata=metadata)
        self.assertEqual(result["status"], "unavailable")

    def test_corrupted_png_chunk_is_rejected(self):
        data = bytearray(self.baseline.read_bytes())
        data[41] ^= 0x01
        self.baseline.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "corrupt PNG chunk"):
            compare_snapshots.read_png(self.baseline)


if __name__ == "__main__":
    unittest.main()
