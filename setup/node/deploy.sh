#!/bin/bash
# Put the node's copy of Conn's code on a shared machine, at one recorded commit, with its stamp (README "How the code reaches the node").
# It runs on the owner's machine, inside a conn checkout. The shared machine gets files and nothing else: no git, no remote, no push, no ROADMAP or docs
# outside setup/. What goes is decided in one place, stamp.js (setup/ and the organizer's page, minus the reader store, the store API, the browser gates).
#
# Usage: bash setup/node/deploy.sh plan|apply [--host sigma] [--commit <rev>] [--dest '~/workspace/conn']
#   plan   (default) build the copy in a scratch folder here and print the exact commands that would run on the host. Nothing is run there.
#   apply  run those commands: copy the files (tar over ssh, over the files already there: nothing is deleted), then check the stamp on the host.
# --host is an ssh alias (default sigma). --commit is any rev of this checkout (default HEAD); only committed files are copied, so a working tree's edits never travel.
# CONN_NODE_SSH names another ssh program (a test's stand-in). The ssh options are fixed: no password prompt, a host key that must already be known, no agent forwarding.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HOST=sigma
REV=HEAD
# The ~ stays unexpanded on purpose: the host's shell expands it, not this one.
# shellcheck disable=SC2088
DEST='~/workspace/conn'
MODE=plan
SSH="${CONN_NODE_SSH:-ssh}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    plan|apply) MODE="$1"; shift ;;
    --host) HOST="${2:-}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    --commit) REV="${2:-}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    --dest) DEST="${2:-}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
# The first character is not "-": ssh would read such a word as one of its own options.
if [[ ! "$HOST" =~ ^[A-Za-z0-9_][A-Za-z0-9_.@-]*$ ]]; then echo "Not a host alias: $HOST" >&2; exit 2; fi
if [[ ! "$DEST" =~ ^[~A-Za-z0-9_./-]+$ ]]; then echo "Not a plain folder path: $DEST" >&2; exit 2; fi

REPO="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || { echo "This must run inside a conn checkout (git): the copy is made from a commit." >&2; exit 1; }
COMMIT="$(git -C "$REPO" rev-parse --verify "${REV}^{commit}")" || { echo "No such commit: $REV" >&2; exit 1; }
SUBJECT="$(git -C "$REPO" log -1 --format=%s "$COMMIT" | cut -c1-90)"
git -C "$REPO" cat-file -e "$COMMIT:setup/node/node.sh" 2>/dev/null || { echo "Commit ${COMMIT:0:12} has no setup/node/node.sh, so a copy of it could not be started." >&2; exit 1; }

# What goes, and how the stamp is made, comes from stamp.js. The host later checks the copy with the stamp.js that travels in the commit, so the two must be one file: a commit
# whose stamp.js is not this checkout's is deployed from a checkout of that commit.
if ! git -C "$REPO" cat-file blob "$COMMIT:setup/node/stamp.js" 2>/dev/null | cmp -s - "$HERE/stamp.js"; then
  echo "Commit ${COMMIT:0:12} has a different setup/node/stamp.js from this checkout's, so its copy could be stamped by one set of rules and checked by another. Check out that commit and run its deploy.sh." >&2
  exit 1
fi

SPECS=()
while IFS= read -r line; do SPECS+=("$line"); done < <(node "$HERE/stamp.js" pathspecs)

# The staging folder is scratch (left for the system's temp cleanup; nothing here deletes anything).
STAGE="$(mktemp -d "$(printf %s "${TMPDIR:-/tmp}" | sed 's|/*$||')/conn-node-stage.XXXXXX")"
git -C "$REPO" archive --format=tar "$COMMIT" -- "${SPECS[@]}" | tar -x -C "$STAGE"
node "$HERE/stamp.js" write --root "$STAGE" --commit "$COMMIT"
COUNT="$(find "$STAGE" -type f | wc -l | tr -d ' ')"
SIZE="$(du -sk "$STAGE" | cut -f1)"

SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no)
# Quoted for the host's shell: ~ is expanded there, not here.
COPY_CMD="mkdir -p $DEST && tar -xf - -C $DEST"
VERIFY_CMD="bash $DEST/setup/node/node.sh verify --expect $COMMIT"

echo "Commit:  ${COMMIT:0:12}  $SUBJECT"
echo "Staged:  $STAGE  ($COUNT files, about $((SIZE / 1024)) MB, stamped)"
echo "On $HOST:"
echo "  1. COPYFILE_DISABLE=1 tar --format ustar -C $STAGE -cf - setup apps | $SSH ${SSH_OPTS[*]} $HOST '$COPY_CMD'"
echo "  2. $SSH ${SSH_OPTS[*]} $HOST '$VERIFY_CMD'"
if [[ "$MODE" != apply ]]; then echo "Plan only: nothing was run on $HOST. Run again with apply to do it."; exit 0; fi

# COPYFILE_DISABLE: no macOS resource-fork entries (._name files) in the archive.
COPYFILE_DISABLE=1 tar --format ustar -C "$STAGE" -cf - setup apps | "$SSH" "${SSH_OPTS[@]}" "$HOST" "$COPY_CMD"
"$SSH" "${SSH_OPTS[@]}" "$HOST" "$VERIFY_CMD"
