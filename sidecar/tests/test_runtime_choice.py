import importlib.util
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "runtime" / "sitecustomize.py"


def path_after_start(release: str, environment: dict) -> list[str]:
    """sys.path of a bundled Python on that kernel. The script runs as it does at start."""
    uname = mock.Mock(release=release)
    with mock.patch.object(os, "uname", return_value=uname), mock.patch.dict(
        os.environ, environment, clear=True
    ), mock.patch.object(sys, "path", ["stdlib"]):
        spec = importlib.util.spec_from_file_location("bundled_sitecustomize", SCRIPT)
        spec.loader.exec_module(importlib.util.module_from_spec(spec))
        return sys.path


class RuntimeChoiceTests(unittest.TestCase):
    def test_fast_build_from_macos_26_2(self):
        fast = [os.path.join(sys.prefix, "lib", "mlx-macos26"), "stdlib"]
        for release in ("25.2.0", "25.6.0", "26.0.0"):
            self.assertEqual(path_after_start(release, {}), fast, release)

    def test_compatible_build_before(self):
        for release in ("23.6.0", "24.6.0", "25.0.0", "25.1.0"):
            self.assertEqual(path_after_start(release, {}), ["stdlib"], release)

    def test_compatible_build_can_be_forced(self):
        self.assertEqual(path_after_start("25.6.0", {"GLOBE_DICTATE_MLX": "compatible"}), ["stdlib"])


if __name__ == "__main__":
    unittest.main()
