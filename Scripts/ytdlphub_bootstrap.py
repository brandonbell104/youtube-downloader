"""Makes Python's binary standard-library modules importable from frameworks.

App Store validation rejects loose Mach-O files inside an app bundle, so the
~70 extension modules that normally live in `lib-dynload` are repackaged at
build time as `Frameworks/<module>.framework`, with the module binary as each
framework's `CFBundleExecutable` (see `Scripts/install-python-runtime.sh`).

That makes them invisible to Python's ordinary finder, which looks for files
named like `_ssl.cpython-313-iphoneos.so` on `sys.path`. Inside a framework the
binary is just `_ssl`. The finder below closes that gap: it maps a top-level
module name to the binary inside the matching framework and loads it with
`ExtensionFileLoader`, which accepts any filename.

Imported for its side effect; `install()` is idempotent.
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import sys


def frameworks_directory() -> str:
    """The app bundle's Frameworks directory.

    This module is installed at `<bundle>/python-packages/`, so the bundle root
    is one level up. Derived from `__file__` rather than passed in, so nothing
    has to thread a path through the Objective-C bridge.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(os.path.dirname(here), "Frameworks")


class FrameworkFinder:
    """Resolves top-level extension modules to their framework binaries."""

    def __init__(self, directory: str) -> None:
        self.directory = directory

    def _binary_for(self, fullname: str) -> str | None:
        # Only top-level names: a dotted name belongs to a package, and every
        # module packaged this way came from lib-dynload, which is flat.
        if "." in fullname:
            return None
        candidate = os.path.join(self.directory, fullname + ".framework", fullname)
        return candidate if os.path.isfile(candidate) else None

    def find_spec(self, fullname, path=None, target=None):
        binary = self._binary_for(fullname)
        if binary is None:
            return None
        loader = importlib.machinery.ExtensionFileLoader(fullname, binary)
        return importlib.util.spec_from_file_location(fullname, binary, loader=loader)

    # Python still calls this on some paths; absence of it is only a warning,
    # but answering keeps the import system quiet.
    def invalidate_caches(self) -> None:
        return None


def install() -> bool:
    """Append the finder to `sys.meta_path`. True if it is in place."""
    if any(isinstance(finder, FrameworkFinder) for finder in sys.meta_path):
        return True

    directory = frameworks_directory()
    if not os.path.isdir(directory):
        return False

    # Appended rather than prepended: builtin and frozen modules, and anything
    # already on sys.path, should keep winning.
    sys.meta_path.append(FrameworkFinder(directory))
    return True


installed = install()
