#!/bin/bash
# ログインの内蔵の検証機の通し（verify/login）の、検証機の側の補助。検証機（simwifi）の ~/aka-work/login/tools に置き、drive.sh が ssh で呼ぶ。
#
#   ./login.sh <サブコマンド> [引数]
#
# サブコマンド:
#   setup          compose の置き場所（~/aka-work/login/ossbss）に .env・KEK・証明書（形だけ）・Tunnel のトークンを置く
#   up             docker compose up -d して healthy まで待つ
#   down           docker compose down -v（DB も消す）
#   ps             docker compose ps
#   sql <SQL>      PostgreSQL に SQL を流し、値だけを出す
#   logs <サービス> [--since …]  コンテナのログ
#   curl <引数...> compose のネットワークの中から curl（Cloudflare を通さずに aka-ossbss へ直接）
#   audit          監査ログの日ごとのファイルを全部出す
#   restart        aka-ossbss だけを作り直す（.env を読み直す）
#   env-set <名前> <値>  .env の 1 行を書き換える
#
# 値（公開しない）は ~/aka-work/login/site.env（drive.sh の prepare が置く）。Tunnel のトークンは ~/aka-work/login-lab/tunnel-token（利用者が端末で置く）。
set -euo pipefail
W=$HOME/aka-work/login
D=$W/ossbss
TOKEN=$HOME/aka-work/login-lab/tunnel-token
CURL_IMAGE=curlimages/curl:8.11.1
export COMPOSE_PROJECT_NAME=lgossbss
dc() { (cd "$D" && docker compose "$@"); }

cmd=${1:?サブコマンド}
shift
case $cmd in
setup)
	. "$W/site.env"
	[ -s "$TOKEN" ] || { echo "Tunnel のトークンがない: $TOKEN" >&2; exit 1; }
	mkdir -p "$D/secrets" "$D/certs" "$D/audit"
	if [ ! -e "$D/.env" ]; then
		umask 077
		cat > "$D/.env" << EOF
# 検証機の通し。aka-provisioner と下流は置かない（compose.yaml だけ）。
COMPOSE_FILE=compose.yaml
OSSBSS_VERSION=${OSSBSS_VERSION:-dev}
OSSBSS_DB_PASSWORD=$(openssl rand -hex 24)
OSSBSS_ACCESS_TEAM_DOMAIN=$OSSBSS_ACCESS_TEAM_DOMAIN
OSSBSS_ACCESS_AUD=$OSSBSS_ACCESS_AUD
OSSBSS_INITIAL_ADMIN_EMAIL=$ADMIN_EMAIL
OSSBSS_LOGIN_ORIGIN=$CUST
OSSBSS_LOGIN_ARGON2=m=65536,t=3,p=4
# aka-provisioner はない。届かない宛先にしてすぐ諦めさせる（ダッシュボードは「届かない」のまま）。
OSSBSS_PROVISIONER_URL=https://127.0.0.1:1/admin/v2
OSSBSS_PROVISIONER_TIMEOUT=2s
TZ=Asia/Tokyo
EOF
	fi
	# KEK は、コンテナを一度でも動かす前に作る（運用ガイド 2.2 の 2）。
	[ -s "$D/secrets/kek" ] || (umask 077 && openssl rand -hex 32 > "$D/secrets/kek")
	# aka-provisioner の証明書は形だけ（aka-provisioner なし）。クライアントは aka-ossbss のコマンドで、サーバーは自己署名で作る。
	if [ ! -s "$D/certs/provisioner-client.pem" ]; then
		docker run --rm lgossbss-aka-ossbss:latest gen-client-cert -name aka-ossbss 2> /dev/null | (umask 077 && cat > "$D/certs/provisioner-client.pem")
		(umask 077 && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /dev/null -out "$D/certs/provisioner-server.pem" \
			-days 30 -subj /CN=aka-provisioner -addext subjectAltName=DNS:aka-provisioner 2> /dev/null)
	fi
	install -m 600 "$TOKEN" "$D/secrets/tunnel-token"
	sudo chown -R 65532:65532 "$D/secrets" "$D/certs" "$D/audit"
	sudo chmod 600 "$D/secrets/kek" "$D/secrets/tunnel-token" "$D/certs/"*.pem
	ls -la "$D" "$D/secrets" "$D/certs" | sed -E 's/ +[0-9]+ [A-Z][a-z]{2} .*:[0-9]{2} / … /'
	;;
up)
	dc up -d --no-build
	for i in $(seq 1 60); do
		s=$(docker inspect -f '{{.State.Health.Status}}' lgossbss-aka-ossbss-1 2> /dev/null || true)
		[ "$s" = healthy ] && break
		sleep 2
	done
	dc ps --format '{{.Service}} {{.State}} {{.Status}} [{{.Ports}}]'
	;;
down) dc down -v ;;
ps) dc ps --format '{{.Service}} {{.State}} {{.Status}} [{{.Ports}}]' ;;
sql) printf '%s\n' "$1" | dc exec -T postgres psql -U ossbss -d ossbss -At -v ON_ERROR_STOP=1 ;;
logs) dc logs --no-color --no-log-prefix "$@" ;;
curl) docker run --rm --network lgossbss_default "$CURL_IMAGE" "$@" ;;
audit)
	sudo find "$D/audit" -name '*.gz' -exec zcat {} +
	sudo find "$D/audit" -name '*.jsonl' -exec cat {} +
	;;
restart) dc up -d --no-build --force-recreate aka-ossbss ;;
env-set)
	k=$1 v=$2
	if grep -q "^$k=" "$D/.env"; then sed -i "s#^$k=.*#$k=$v#" "$D/.env"; else echo "$k=$v" >> "$D/.env"; fi
	grep "^$k=" "$D/.env"
	;;
*)
	echo "知らないサブコマンド: $cmd" >&2
	exit 2
	;;
esac
