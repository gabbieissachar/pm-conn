#!/bin/sh
# A recording hook for the permission-prompt lab (ROADMAP N11). It is installed only in the lab's Claude, through `--settings`, and it
# reports nothing to Herdr: it appends one line to a file, "<epoch> <hook event> <notification type> <tool name>", so the lab can say
# which of Claude's own hook events fire at a permission prompt and at each answer. No tool input, prompt or path is kept.
#
# usage (from a Claude hook entry): record-hook.sh <events file>
set -u
out=${1:-}
[ -n "$out" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)
printf '%s' "$payload" | jq -r --arg t "$(date +%s)" '[$t, (.hook_event_name // "?"), (.notification_type // "-"), (.tool_name // "-")] | join(" ")' >> "$out" 2>/dev/null
exit 0
