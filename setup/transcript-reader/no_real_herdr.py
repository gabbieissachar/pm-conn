"""A test reaches a real Herdr only when CONN_TEST_REAL_HERDR=1 says so, never because the shell carries HERDR_*.

Import it before the reader. Without the variable it drops every HERDR_* name and puts a `herdr` that answers nothing (no-herdr/) first on PATH,
so the suite and every process it starts meet that one.
"""

import os
from pathlib import Path

OPT_IN = "CONN_TEST_REAL_HERDR"
STAND_IN = Path(__file__).resolve().parent / "no-herdr"

if os.environ.get(OPT_IN) != "1":
    for name in [name for name in os.environ if name.startswith("HERDR_")]:
        del os.environ[name]
    os.environ["PATH"] = str(STAND_IN) + os.pathsep + os.environ.get("PATH", os.defpath)
