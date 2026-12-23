#!/usr/bin/env python3
"""Keep a small kit of skills and hooks the same in every Claude account (the command line of claude_account_kit.py).

    claude-account-kit.py init --from <account> [--write [--replace]]   show the kit a reference account makes; --write saves it
    claude-account-kit.py check [--account <name> | --all] [--json]     read-only: what each account lacks, by name
    claude-account-kit.py show  --account <name>                        the exact changes apply would make, and a digest
    claude-account-kit.py apply --account <name> --go [--expect <digest>]
    claude-account-kit.py undo  --account <name> --go                   take out exactly what the last apply added

The accounts are the ones in the owner's account map (`~/.config/conn/claude-accounts.json`, the switch tool's), the kit is the owner's
`~/.config/conn/claude-kit.json`. The switch tool (claude-account-switch.py) checks the kit in its preview and applies it at every `--execute`.
`check` only reads. `apply` and `undo` write only the `hooks` key of an account's settings.json and links under its skills folder, and say
exactly what they changed; `claude_account_kit.py` explains the safety rules.
"""

from __future__ import annotations

import sys

import claude_account_kit as KIT
from claude_config_dirs import load_script


def main(argv: list[str] | None = None) -> int:
    switch = load_script("claude-account-switch.py")
    return KIT.main(sys.argv[1:] if argv is None else argv, switch.load_accounts, (switch.SwitchError,))


if __name__ == "__main__":
    sys.exit(main())
