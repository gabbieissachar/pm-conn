#!/bin/bash
# Prints the commands that copy a shared machine's Claude logs into this machine's reader store, one way. It runs nothing: read them, then run them yourself.
# It is for the owner's machine (the MacBook). The shared machine never dials back, and nothing is installed or changed on it.
#
# Usage: bash setup/node/pull-logs.sh <ssh name>
#   <ssh name>  the shared machine's name in your ssh configuration. Its host key must already be known.
# Its sessions are labelled "sigma". They go into the reader store's folder: CONN_READER_STORE_DIR, else ~/.config/conn-transcript-reader/store.
# What it copies: the *.jsonl files under projects/ in the machine's ~/.claude and every ~/.claude-* folder, and nothing else. No symlink is copied, nothing is
# deleted here, and a file over 512 MB is left. The store reads them on its next pass (store/README.md "Other machines' logs").

set -euo pipefail

ID=sigma
STORE="${CONN_READER_STORE_DIR:-$HOME/.config/conn-transcript-reader/store}"
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; exit 2; }

[[ $# -eq 1 ]] || usage
HOST="$1"
# The first character is not "-": ssh would read such a word as one of its own options.
if [[ ! "$HOST" =~ ^[A-Za-z0-9_][A-Za-z0-9_.@-]*$ ]]; then echo "Not a host alias: $HOST" >&2; exit 2; fi
# The folder goes between single quotes in what is printed.
if [[ "$STORE" != /* || "$STORE" == *"'"* ]]; then echo "The store folder must be a full path without a quote mark: $STORE" >&2; exit 2; fi

DEST="${STORE%/}/peer-logs/$ID"
SSH_LINE="ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes -o ExitOnForwardFailure=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=3"
# Recursive, times kept, compressed. Not -a: that would copy symlinks. Owner-only comes from the chmod after the copy: macOS's openrsync does not apply the umask and does not take --chmod=F600,D700. Each include is anchored at the far home folder, and the last line leaves out everything else.
FILTERS=""
for folder in '.claude' '.claude-*'; do
  FILTERS+=" --include='/$folder/' --include='/$folder/projects/' --include='/$folder/projects/**/' --include='/$folder/projects/**.jsonl'"
done
COPY="-rtz --prune-empty-dirs --max-size=512m$FILTERS --exclude='*' -e '$SSH_LINE' $HOST:./ '$DEST/'"

cat <<TEXT
# The other machine is shared, so use a current rsync here: 3.4 or later closed ways a hostile sender could write outside the folder (check: rsync --version).
# 1. Make the folder, readable by you alone.
( umask 077; mkdir -p '$DEST' )
# 2. A dry run: lists what would be copied and copies nothing. Only .jsonl files under a .claude folder's projects/ should be listed.
rsync -n -v $COPY
# 3. The copy. Run it again any time for what is new, and the line in step 4 after it each time.
( umask 077; rsync -v $COPY )
# 4. Make what was copied readable by you alone.
chmod -R go-rwx '$DEST'
TEXT
