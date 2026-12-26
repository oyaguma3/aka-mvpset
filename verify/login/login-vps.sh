#!/bin/bash
# ログインの内蔵の通し（verify/login）を、検証環境の VPS の管理面（配置済みの aka-ossbss）を相手に流すときの補助。
# drive.sh（VPS=1）が管理面の ~/aka-login に置いて ssh で呼ぶ。読むだけ（SQL は drive.sh が渡すものをそのまま流す）で、
# compose の起動・停止・片付けはしない。
#
#   login-vps.sh <サブコマンド> [引数]
#     ps             docker compose ps
#     sql <SQL>      PostgreSQL に SQL を流し、値だけを出す
#     logs <サービス> [--since …]  コンテナのログ
#     curl <引数...> Cloudflare を通さずに aka-ossbss へ直接（ホストの curl。http://aka-ossbss:8446・:8447 をコンテナのアドレスに向ける）
#     audit          監査ログの日ごとのファイルを全部出す
set -euo pipefail
D=${OSSBSS_DIR:-/opt/aka-ossbss}
dc() { (cd "$D" && docker compose "$@"); }

cmd=${1:?サブコマンド}
shift
case $cmd in
ps) dc ps --format '{{.Service}} {{.State}} {{.Status}} [{{.Ports}}]' ;;
sql) printf '%s\n' "$1" | dc exec -T postgres psql -U ossbss -d ossbss -At -v ON_ERROR_STOP=1 ;;
logs) dc logs --no-color --no-log-prefix "$@" ;;
curl)
	c=$(dc ps -q aka-ossbss)
	ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$c" | awk '{print $1}')
	curl --connect-to "aka-ossbss:8446:$ip:8446" --connect-to "aka-ossbss:8447:$ip:8447" "$@"
	;;
audit)
	sudo find "$D/audit" -name '*.gz' -exec zcat {} +
	sudo find "$D/audit" -name '*.jsonl' -exec cat {} +
	;;
*)
	echo "知らないサブコマンド: $cmd" >&2
	exit 2
	;;
esac
