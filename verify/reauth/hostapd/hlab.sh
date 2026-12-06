#!/bin/sh
# hostapd 2.12 を EAP サーバーにして、実機が仮名と再認証 ID をどう使うかを取るラボ。
# 置いた場所（例: 検証機の ~/aka-work/hostapd-lab）で動かす。使い方は README.md。
#
# コンテナは 4 つ:
#   hlab-net      公開するポート（UDP の認証と Accounting）を持つだけの入れ物
#   hlab-hlr      hlr_auc_gw（Milenage。secret/milenage_db を読む）
#   hlab-hostapd  hostapd（RADIUS 認証サーバー。hlab-net のネットワークを使う）
#   hlab-cap      tcpdump（hlab-net のネットワークで RADIUS のパケットを残す）
# hostapd を入れ替えても、hlr_auc_gw（SQN）と tcpdump は動いたままにする。
set -eu

DIR=$(cd "$(dirname "$0")" && pwd)
cd "$DIR"

IMAGE=${HLAB_IMAGE:-hostapd-lab:2.12}
# site.env: 置いた場所ごとの値（公開しない）
#   HLAB_BIND     受けるアドレス（既定 127.0.0.1）
#   HLAB_CLIENT   RADIUS クライアント（AP のアドレス。例 192.0.2.10/32）
#   HLAB_AUTH_PORT / HLAB_ACCT_PORT  受けるポート（既定 1812 / 1813。HLAB_ACCT_PORT=0 で Accounting を受けない）
[ -f site.env ] && . ./site.env
HLAB_BIND=${HLAB_BIND:-127.0.0.1}
HLAB_CLIENT=${HLAB_CLIENT:-}
HLAB_AUTH_PORT=${HLAB_AUTH_PORT:-1812}
HLAB_ACCT_PORT=${HLAB_ACCT_PORT:-1813}

# state.env: 場面ごとに変える値（set で書き換える）
#   MODE        eap_sim_id（0 どちらも渡さない、1 仮名だけ、2 再認証 ID だけ、3 両方。
#               4〜7 は 0〜3 に加えて、EAP-Response/Identity をそのまま使い AKA-Identity の往復を省く）
#   LIMIT       eap_sim_aka_fast_reauth_limit（フル認証 1 回の後に許す高速再認証の回数）
#   ST          Access-Accept の Session-Timeout の秒（0 は付けない）
#   RESULT_IND  eap_sim_aka_result_ind（AT_RESULT_IND。0 か 1）
MODE=3
LIMIT=1000
ST=0
RESULT_IND=0
[ -f state.env ] && . ./state.env

U="$(id -u):$(id -g)"
now() { date '+%Y-%m-%dT%H:%M:%S%z'; }
die() { echo "hlab: $*" >&2; exit 1; }
running() { [ -n "$(docker ps -q --filter "name=^$1\$")" ]; }

save_state() {
	printf 'MODE=%s\nLIMIT=%s\nST=%s\nRESULT_IND=%s\n' "$MODE" "$LIMIT" "$ST" "$RESULT_IND" > state.env
}

init() {
	mkdir -p conf secret run data logs cap
	chmod 700 secret data logs cap conf
	if [ ! -f conf/secret ]; then
		(umask 077; LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24 > conf/secret)
		echo "hlab: 共有シークレットを conf/secret に作りました（AP の側に同じ値を入れる）"
	fi
	if [ ! -f secret/milenage_db ]; then
		(umask 077; cat > secret/milenage_db <<'EOF'
# IMSI Ki OPc AMF SQN（1 行に SIM 1 枚。空白で区切る。Ki と OPc は 16 進 32 桁、AMF は 4 桁、SQN は 12 桁）
# 例: 001010000000001 00112233445566778899aabbccddeeff 00112233445566778899aabbccddeeff 8000 000000000000
EOF
		)
		echo "hlab: secret/milenage_db のひな形を作りました（SIM の鍵は端末で直接書く）"
	fi
	[ -f state.env ] || save_state
}

render() {
	[ -f conf/secret ] || die "conf/secret がない（先に init）"
	[ -n "$HLAB_CLIENT" ] || die "site.env に HLAB_CLIENT（AP のアドレス）がない"
	umask 077
	printf '%s\t%s\n' "$HLAB_CLIENT" "$(cat conf/secret)" > conf/radius_clients
	{
		cat <<EOF
driver=none
interface=hlab
radius_server_clients=/conf/radius_clients
radius_server_auth_port=1812
EOF
		if [ "$HLAB_ACCT_PORT" != 0 ]; then
			printf 'radius_server_acct_port=1813\nradius_server_acct_log=1\n'
		fi
		cat <<EOF
eap_server=1
eap_user_file=/conf/eap_user
eap_sim_db=unix:/tmp/hlr_auc_gw.sock db=/data/hostapd.db
eap_sim_id=$MODE
eap_sim_aka_fast_reauth_limit=$LIMIT
eap_sim_aka_result_ind=$RESULT_IND
EOF
	} > conf/hostapd.conf
	# ID の先頭の文字で方式を決める（0・2・4 は AKA、6・7・8 は AKA'）。
	# どれにも当たらない ID（匿名の ID など）は AKA' から始め、端末が Nak で AKA を望めば AKA にする。
	: > conf/eap_user
	while read -r pat methods; do
		printf '%s\t%s\n' "$pat" "$methods" >> conf/eap_user
		if [ "$ST" != 0 ]; then
			printf 'radius_accept_attr=27:d:%s\n' "$ST" >> conf/eap_user
		fi
	done <<'EOF'
"0"* AKA
"2"* AKA
"4"* AKA
"6"* AKA'
"7"* AKA'
"8"* AKA'
* AKA',AKA
EOF
}

start_net() {
	running hlab-net && return 0
	docker rm -f hlab-net >/dev/null 2>&1 || true
	set -- -p "$HLAB_BIND:$HLAB_AUTH_PORT:1812/udp"
	if [ "$HLAB_ACCT_PORT" != 0 ]; then
		set -- "$@" -p "$HLAB_BIND:$HLAB_ACCT_PORT:1813/udp"
	fi
	docker run -d --name hlab-net "$@" "$IMAGE" sleep infinity >/dev/null
}

start_hlr() {
	docker rm -f hlab-hlr >/dev/null 2>&1 || true
	rm -f run/hlr_auc_gw.sock
	docker run -d --name hlab-hlr --network none --user "$U" \
		-v "$DIR/secret:/secret:ro" -v "$DIR/run:/tmp" \
		"$IMAGE" hlr_auc_gw -s /tmp/hlr_auc_gw.sock -m /secret/milenage_db >/dev/null
}

start_hostapd() {
	docker rm -f hlab-hostapd >/dev/null 2>&1 || true
	# 前の hostapd が残したソケット（コンテナの中では PID が同じなので、残っているとつなげない）
	rm -f run/eap_sim_db_*
	render
	echo "$(now) hostapd start MODE=$MODE LIMIT=$LIMIT ST=$ST RESULT_IND=$RESULT_IND" >> logs/marks.log
	docker run -d --name hlab-hostapd --network container:hlab-net --user "$U" \
		-v "$DIR/conf:/conf:ro" -v "$DIR/run:/tmp" -v "$DIR/data:/data" -v "$DIR/logs:/logs" \
		"$IMAGE" hostapd -ddt -f /logs/hostapd.log /conf/hostapd.conf >/dev/null
}

start_cap() {
	running hlab-cap && return 0
	docker rm -f hlab-cap >/dev/null 2>&1 || true
	docker run -d --name hlab-cap --network container:hlab-net -v "$DIR/cap:/cap" \
		"$IMAGE" tcpdump -i eth0 -p -U --immediate-mode -Z root -w "/cap/radius-$(date +%Y%m%d-%H%M%S).pcap" \
		'udp port 1812 or udp port 1813' >/dev/null
}

stop_cap() {
	# INT で止めて、書き終わるのを待つ
	if running hlab-cap; then
		docker kill -s INT hlab-cap >/dev/null 2>&1 || true
		docker wait hlab-cap >/dev/null 2>&1 || true
	fi
	docker rm -f hlab-cap >/dev/null 2>&1 || true
	# tcpdump は root で書くので、持ち主を戻す
	docker run --rm -v "$DIR/cap:/cap" "$IMAGE" chown -R "$U" /cap
	chmod 600 cap/*.pcap 2>/dev/null || true
}

sql() { docker exec hlab-hostapd sqlite3 -batch /data/hostapd.db "$1"; }

cmd=${1:-help}
[ $# -gt 0 ] && shift
case "$cmd" in
init)
	init
	;;
up)
	init
	start_net
	start_hlr
	start_hostapd
	start_cap
	sleep 1
	"$0" status
	;;
restart)
	# hostapd だけを入れ替える（設定の読み直し。hlr_auc_gw の SQN と tcpdump はそのまま）
	start_hostapd
	sleep 1
	"$0" status
	;;
restart-hlr)
	# milenage_db を書き換えた後に（SQN はファイルの値から数え直す）
	start_hlr
	;;
set)
	[ $# -eq 2 ] || die "set <MODE|LIMIT|ST|RESULT_IND> <値>"
	case "$1" in
	MODE) MODE=$2 ;;
	LIMIT) LIMIT=$2 ;;
	ST) ST=$2 ;;
	RESULT_IND) RESULT_IND=$2 ;;
	*) die "知らない設定: $1" ;;
	esac
	save_state
	start_hostapd
	sleep 1
	"$0" status
	;;
mark)
	# 場面の区切りを記録する（hostapd のログと時刻で照らす）
	echo "$(now) $*" >> logs/marks.log
	tail -1 logs/marks.log
	;;
db)
	# 仮名と再認証の文脈（鍵は出さない）
	echo "-- pseudonyms"
	sql "SELECT permanent, pseudonym FROM pseudonyms;" 2>/dev/null || true
	echo "-- reauth"
	sql "SELECT permanent, reauth_id, counter FROM reauth;" 2>/dev/null || true
	;;
drop)
	case "${1:-}" in
	reauth) sql "DELETE FROM reauth;" ;;
	pseudonym) sql "DELETE FROM pseudonyms;" ;;
	all) sql "DELETE FROM reauth; DELETE FROM pseudonyms;" ;;
	*) die "drop <reauth|pseudonym|all>" ;;
	esac
	echo "$(now) drop $1" >> logs/marks.log
	"$0" db
	;;
ids)
	# hostapd のログから、認証ごとの ID の流れを 1 行ずつ出す
	python3 -I "$DIR/ids.py" logs/hostapd.log logs/marks.log "$@"
	;;
milenage-check)
	# 鍵の値は出さず、行の形だけを確かめる
	awk '
		/^[[:space:]]*(#|$)/ { next }
		{
			ok = (NF >= 5 && $1 ~ /^[0-9]{14,15}$/ && $2 ~ /^[0-9a-fA-F]{32}$/ && $3 ~ /^[0-9a-fA-F]{32}$/ && $4 ~ /^[0-9a-fA-F]{4}$/ && $5 ~ /^[0-9a-fA-F]{12}$/)
			printf "%s… 欄 %d %s\n", substr($1, 1, 6), NF, (ok ? "OK" : "形が違う")
			n++; if (!ok) bad++
		}
		END { printf "%d 行、形が違う行 %d\n", n, bad; exit (bad > 0) }
	' secret/milenage_db
	;;
status)
	docker ps -a --filter name=hlab- --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'
	echo "MODE=$MODE LIMIT=$LIMIT ST=$ST RESULT_IND=$RESULT_IND"
	if [ -f logs/hostapd.log ]; then
		grep -a -E 'RADIUS server|Could not|failed|Invalid' logs/hostapd.log | tail -3 || true
	fi
	;;
down)
	stop_cap
	docker rm -f hlab-hostapd hlab-hlr hlab-net >/dev/null 2>&1 || true
	echo "$(now) down" >> logs/marks.log
	;;
clean)
	# 止めて、鍵・仮名の DB・ソケット・設定を消す（logs と cap は残す。手元へ写してから消す）
	"$0" down
	rm -rf secret data run conf state.env
	;;
*)
	sed -n '2,12p' "$0"
	echo "hlab.sh init|up|restart|restart-hlr|set <名前> <値>|mark <文>|db|drop <reauth|pseudonym|all>|ids|milenage-check|status|down|clean"
	;;
esac
