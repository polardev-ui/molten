#!/usr/bin/env python3
"""Remove the builder's home folder from compiled programs (same length, so nothing moves). Run before signing."""
import os, sys
home = (os.path.expanduser("~") + "/").encode()
blank = b"/" + b"build".ljust(len(home) - 2, b"_")[: len(home) - 2] + b"/"
for path in sys.argv[1:]:
    data = open(path, "rb").read()
    if home in data:
        open(path, "r+b").write(data.replace(home, blank))
