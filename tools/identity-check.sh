#!/bin/bash
# Stops a commit that carries a real email address from reaching this public repository.
#
#   tools/identity-check.sh pre-push <remote> <url>   called by .githooks/pre-push, with git's list of refs on stdin: only the maintainer's noreply address may go out
#   tools/identity-check.sh ci <base commit>          called by CI: any GitHub noreply address may, so a contributor's does too
#
# Turn the hook on in each clone:
#   git config core.hooksPath .githooks
#   git config user.name gabbieissachar
#   git config user.email 209401311+gabbieissachar@users.noreply.github.com
# A contributor who pushes to a fork sets CONN_PUSH_EMAIL to their own noreply address (GitHub, Settings > Emails, shows it).
#
# It reads the author, the committer and the trailers of each new commit. GitHub's own merges are committed by noreply@github.com.
set -euo pipefail
MODE="${1:-}"
MINE="${CONN_PUSH_EMAIL:-209401311+gabbieissachar@users.noreply.github.com}"
NONE=0000000000000000000000000000000000000000

allowed() {
  [[ "$1" == noreply@github.com ]] && return 0
  if [[ "$MODE" == pre-push ]]; then [[ "$1" == "$MINE" ]]; else [[ "$1" == *@users.noreply.github.com ]]; fi
}

bad=0
check() {  # check <git log arguments...>: names each commit that carries another address
  local commit address
  while IFS=' ' read -r commit address; do
    [[ -n "$address" ]] || continue
    allowed "$address" || { echo "commit $commit carries an address that may not be published" >&2; bad=1; }
  done < <(git log --format='%h %ae%n%h %ce' "$@"
           git log --format='%h%x00%(trailers:only,unfold)' -z "$@" | tr '\0' '\n' | awk '/^[0-9a-f]+$/ { c = $1; next } { while (match($0, /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+/)) { print c, substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH) } }')
}

case "$MODE" in
  pre-push)
    remote="${2:-origin}"
    while read -r _ local_sha _ remote_sha; do
      [[ "$local_sha" == "$NONE" ]] && continue                      # a branch is being deleted
      if [[ "$remote_sha" != "$NONE" ]] && git cat-file -e "$remote_sha^{commit}" 2>/dev/null; then check "$remote_sha..$local_sha"
      else check "$local_sha" --not "--remotes=$remote"; fi
    done
    ;;
  ci)
    base="${2:-}"
    if [[ -n "$base" && "$base" != "$NONE" ]] && git cat-file -e "$base^{commit}" 2>/dev/null; then check "$base..HEAD"; else check HEAD; fi
    ;;
  *) echo "Usage: tools/identity-check.sh pre-push <remote> <url> | ci <base commit>" >&2; exit 2 ;;
esac

if [[ $bad == 1 ]]; then
  echo "Stopped: use a GitHub noreply address (see the head of tools/identity-check.sh), then rewrite those commits: git rebase <base> --exec 'git commit --amend --no-edit --reset-author'" >&2
  exit 1
fi
