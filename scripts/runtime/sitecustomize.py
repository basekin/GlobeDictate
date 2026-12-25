"""Runs at every start of the bundled Python: picks the build of mlx that fits this macOS.

The build for macOS 26.2 is more than twice as fast on M5 chips, but does not load on older systems.
GLOBE_DICTATE_MLX=compatible forces the other one, for tests.
"""

import os
import sys


def is_macos_26_2(kernel_release: str) -> bool:
    # Darwin 25.2 is macOS 26.2. The kernel's version needs no import and is the same for every SDK.
    major, minor = kernel_release.split(".")[:2]
    return (int(major), int(minor)) >= (25, 2)


if is_macos_26_2(os.uname().release) and os.environ.get("GLOBE_DICTATE_MLX") != "compatible":
    sys.path.insert(0, os.path.join(sys.prefix, "lib", "mlx-macos26"))
