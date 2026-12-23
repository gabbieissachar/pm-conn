# Herdr organizer

A local page over Herdr's workspaces, tabs and panes: what runs where, what can be archived, and the commands to do it. The page is `apps/wip-herdr-workspace-organizer.html`; this folder is its server.

```
bash setup/organizer-serve.sh            # http://localhost:8767
bash setup/organizer-serve.sh status
bash setup/organizer-serve.sh stop
```

- The server listens on loopback. Each start makes a token, and every request that reads or changes something needs it (`guard.js`).
- The page previews. Most changes are commands it builds for you to copy into a terminal.
- **Switch now** on the Context tab is the exception: it types into panes. It moves the Claude sessions you ticked to another of your accounts, after a preview and a confirm, and the target account sees their history. The run is a process of its own (`switch-run.js`, `switch-job.js`): it goes on when you close the page, and it has no stop button.
- `adapter.js` runs the tool behind the page, always with fixed argument shapes and never through a shell. `boundary.js` checks every answer that comes from another machine before the page may draw it.
- `--tailnet` also serves the page to your phone over Tailscale, behind a passcode.
- The page asks Google Fonts for two typefaces. Offline it uses the system's.

Tests: `node --test setup/herdr-organizer/test/<name>.test.js`.
