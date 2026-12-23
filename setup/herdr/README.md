# Herdr tools

Herdr keeps named sessions, workspaces, tabs and panes. These tools remember which agent conversation each pane ran, so that a pane can be started again with the same conversation.

| File | What |
|---|---|
| `workspace-organizer.py` | Archive, restore, tidy and move workspaces and tabs. `--help` lists the commands |
| `agent-session-registry.py` | Records pane, client, session id, folder and resume command |
| `agent-session-restore.py` | Starts the recorded conversations again |
| `agent_identity_verifier.py` | Says which conversation a pane really runs. It reads only |
| `agent-session-shortcuts.zsh` | Shell functions around the above: `source setup/herdr/agent-session-shortcuts.zsh` |
| `claude-account-switch.py`, `claude-account-kit.py`, `transfer.py` | Move a Claude Code conversation between two config folders on one Mac, or to another machine |

- Commands that change something print a preview and do nothing until you add `--execute`.
- Pane ids are unique only inside one named Herdr session, so a record is always the session and the pane together.
- The state files go to `setup/herdr/state/`, which git ignores.

A Claude Code pane may use another config folder than `~/.claude` (`CLAUDE_CONFIG_DIR`). `claude_config_dirs.py` is the one place that finds the folders: `~/.claude` and each other `~/.claude*` folder that has `projects/`.

Tests: `python3 setup/herdr/test-<name>.py`. They use temporary folders and a fake `herdr`.
