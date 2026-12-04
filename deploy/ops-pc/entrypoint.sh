#!/bin/sh
# ops-pc の起動（docs/deployment.md §11）。鍵がなければ作って公開鍵を出す。設定がそろっていれば wg-ops を上げる。
set -eu
umask 077
[ -s /state/wg-ops.key ] || wg genkey > /state/wg-ops.key
[ -s /state/pull_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -C ops-pc-pull -f /state/pull_ed25519
# inventory.env に貼る行。1 台目（pc）は PULL_SSH_KEY、2 台目からは PULL_SSH_KEY_<名前>（deploy/bin/render）
name=${OPS_PC_NAME:-pc}
pk=PULL_SSH_KEY
[ "$name" = pc ] || pk=PULL_SSH_KEY_$name
echo "WGOPS_PUB_$name=$(wg pubkey < /state/wg-ops.key)"
echo "$pk=\"$(cat /state/pull_ed25519.pub)\""
if [ -s /state/wg-ops.conf ] && ! grep -q '^PublicKey = <' /state/wg-ops.conf; then
	wg-quick up /state/wg-ops.conf
	trap 'wg-quick down /state/wg-ops.conf; exit 0' TERM INT
	# 見張り（確認事項 T5-16）: 監視ノードとの最後のハンドシェイクが 3 分より古ければ wg-ops を張り直す。張り直すと送信元の
	# ポートが変わり、手元の回線のルーターの NAT の対応も新しくなる（2026-11-11 に返事がないまま止まり、作り直しで戻った）。
	up=$(date +%s)
	start=$up
	while :; do
		sleep 60 &
		wait $!
		/usr/local/bin/pull-watch.sh "$start" || true # 毎朝の取得が動いていなければ知らせる
		now=$(date +%s)
		hs=$(wg show wg-ops latest-handshakes 2> /dev/null | awk '{print $2; exit}')
		[ -n "$hs" ] || hs=0
		last=$hs
		[ "$last" = 0 ] && last=$up
		if [ $((now - last)) -gt 180 ]; then
			echo "$(date -Is) wg-ops: 最後のハンドシェイクから $((now - last)) 秒。張り直す" >&2
			wg-quick down /state/wg-ops.conf > /dev/null 2>&1 || true
			wg-quick up /state/wg-ops.conf > /dev/null 2>&1 || echo "$(date -Is) wg-ops: 張り直しに失敗" >&2
			up=$(date +%s)
		fi
	done
else
	echo "wg-ops の設定がまだない（deploy/bin/render の ops-pc/wg-ops.conf を state/ に置いて作り直す）" >&2
	trap 'exit 0' TERM INT
fi
while :; do sleep 3600 & wait $!; done
