# The reader and the organizer on a shared machine

A "node" is a second machine that runs the reader's lite page and the organizer, for example a Linux server other people also use. You open them from your own Mac through one SSH forward.

**Why a socket.** On a shared machine every account can open `127.0.0.1:<port>`, so loopback is not private there. A node listens on a unix socket in a folder only you can open, and on nothing else.

```
bash setup/node/deploy.sh plan        # show how the files would be copied to the machine; `apply` copies them
bash setup/node/node.sh start         # on the machine: start both servers
bash setup/node/forward.sh --help     # on your Mac: the SSH forward
node setup/node/doctor.js             # what is set up and what is not
```

- `machine.js` decides whether a machine is private or shared. The file `~/.config/fleet/machine.json` says so; without one macOS counts as private and Linux as shared.
- A node has no reader store, no Tasks board and no offline copy.
- The phone listener is off until `node.sh phone on --owner <login>`. It then serves HTTPS on the Tailscale address only, to that login only, behind a passcode.

## Running the tests

`bash setup/node/test.sh node` runs the node's own tests. `bash setup/node/test.sh all` adds the reader's, the organizer's and the Herdr tools'. Many of those open loopback ports, so on a shared machine run them in a network namespace of their own: `unshare --net --map-root-user bash -c 'ip link set lo up; exec bash setup/node/test.sh all'`.
