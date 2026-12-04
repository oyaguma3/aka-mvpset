#!/bin/sh
# Slack に 1 行知らせる（docs/deployment.md §11）。webhook の URL は /state/slack-webhook（600。監視ノードの Alertmanager と同じもの）。
# ファイルがなければ何もしない。  notify.sh <文>
set -u
[ -s /state/slack-webhook ] || exit 0
text="[ops-pc ${OPS_PC_NAME:-pc}] $*"
esc=$(printf '%s' "$text" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' ')
curl -fsS -m 15 -o /dev/null -H 'Content-Type: application/json' --data "{\"text\":\"$esc\"}" "$(cat /state/slack-webhook)" ||
	echo "$(date -Is) Slack に知らせられなかった: $text" >&2
