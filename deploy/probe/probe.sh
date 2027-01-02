#!/usr/bin/env bash
# 外形監視（docs/deployment.md §9.4、確認事項 S5-12）。
#   probe.sh conf  probe.env から radsecproxy の設定を作る（conf/primary.conf・secondary.conf）
#   probe.sh run   各スロットへ EAP-AKA を 1 回ずつ通し、/var/lib/aka-textfile/probe.prom に書く（aka-probe.timer が 1 分ごと）
# 失敗した回は、そのときの記録を /var/lib/aka-probe/failures/<日時>-<スロット>.log に残す（last-<スロット>.log は次の回で上書きされるため）。
# conf/ に AP の証明書（ap.pem・ap.key。radsec-ca が発行）とサーバーCA（server-ca.pem）を置き、radsecproxy（nobody）が読めるよう
# chown -R 65534:65534 conf にする。
set -uo pipefail
D=/opt/aka-probe
. "$D/probe.env"
state=/var/lib/aka-probe
mkdir -p "$state"
# 失敗の記録: 続く失敗は最初の KEEP_FIRST 回と、その後は KEEP_EVERY 回ごと（1 時間ごと）だけ残す。KEEP_DAYS 日より古いものと、KEEP_MAX 個を超えた分は消す
KEEP_FIRST=5 KEEP_EVERY=60 KEEP_DAYS=90 KEEP_MAX=500

conf() {
	local slot
	for slot in primary secondary; do
		cat > "$D/conf/$slot.conf" << CONF
# probe.sh conf が作った（$slot）
ListenUDP *:1812
LogLevel 3
tls default {
    CACertificateFile /probe/conf/server-ca.pem
    CertificateFile /probe/conf/ap.pem
    CertificateKeyFile /probe/conf/ap.key
}
client local {
    type udp
    host 0.0.0.0/0
    secret probe-local-secret
}
server $slot {
    type tls
    host $slot.$SLUG.$DNS_DOMAIN
    port $TENANT_PORT
    secret radsec
    tls default
    certificateNameCheck on
}
realm * {
    server $slot
}
CONF
	done
	echo "作った: $D/conf/primary.conf secondary.conf"
}

one() { # <スロット> <UDP のポート>
	local slot=$1 port=$2 cfg=$state/cfg-$1.yaml casef=$state/case.yaml
	cat > "$cfg" << YAML
radius:
  server_addr: "127.0.0.1:$port"
  secret: "probe-local-secret"
  timeout_ms: 5000
  retries: 1
radius_attrs:
  nas_ip_address: "192.0.2.10"
  nas_identifier: "$SLUG-$AP_NAME"
  called_station_id: "00-11-22-33-44-55:$SSID"
  calling_station_id: "02-00-00-00-00-01"
eap:
  method_mismatch_policy: "warn"
  outer_identity_update_on_permanent_req: true
  permanent_id_policy: "always"
identity:
  realm: "$REALM"
sim:
  imsi: "$IMSI"
  ki: "$KI"
  opc: "$OPC"
  amf: "8000"
  sqn_initial_hex: "000000000000"
sqn_store:
  mode: "file"
  path: "$state/sqn.json"
YAML
	cat > "$casef" << YAML
version: 1
name: probe
identity: "0$IMSI@$REALM"
expect:
  result: accept
YAML
	chmod 600 "$cfg"
	timeout 30 /usr/local/bin/eapaka_test -c "$cfg" run "$casef" > "$state/last-$slot.log" 2>&1
}

keep() { # <スロット> <終了コード> <時間（秒）> <続けての失敗の数>。失敗した回の記録を残し、journal に 1 行出す
	local slot=$1 rc=$2 dur=$3 fails=$4 dir=$state/failures f note=""
	if [ "$fails" -gt $KEEP_FIRST ] && [ $((fails % KEEP_EVERY)) -ne 0 ]; then
		echo "probe failed: slot=$slot fails=$fails exit=$rc duration=${dur}s（記録は間引いた）" >&2
		return 0
	fi
	mkdir -p "$dir" && chmod 700 "$dir"
	f=$dir/$(date +%Y%m%d-%H%M%S)-$slot.log
	[ "$rc" = 124 ] && note="（30 秒の時間切れ）"
	(
		umask 077
		{
			echo "time: $(date +%Y-%m-%dT%H:%M:%S%:z)"
			echo "slot: $slot"
			echo "target: $slot.$SLUG.$DNS_DOMAIN:$TENANT_PORT"
			echo "exit: $rc$note"
			echo "duration_seconds: $dur"
			echo "consecutive_failures: $fails"
			echo "--- eapaka_test（last-$slot.log）"
			cat "$state/last-$slot.log" 2> /dev/null
			echo "--- radsecproxy（AP の役。直近 2 分）"
			timeout 10 docker compose --project-directory "$D" logs --no-color --no-log-prefix --since 2m "$slot" 2>&1 | tail -n 300
		} > "$f"
	)
	echo "probe failed: slot=$slot fails=$fails exit=$rc duration=${dur}s record=$f" >&2
	find "$dir" -maxdepth 1 -name '*.log' -mtime +$KEEP_DAYS -delete
	find "$dir" -maxdepth 1 -name '*.log' | sort | head -n -$KEEP_MAX | xargs -r rm -f
}

run() {
	local slot port t0 t1 ok rc dur fails now
	local tmp
	tmp=$(mktemp /var/lib/aka-textfile/.probe.XXXXXX)
	{
		echo "# HELP aka_probe_success 外形監視の最後の結果（1 が成功）"
		echo "# TYPE aka_probe_success gauge"
		echo "# HELP aka_probe_duration_seconds 外形監視の 1 回の時間"
		echo "# TYPE aka_probe_duration_seconds gauge"
		echo "# HELP aka_probe_consecutive_failures 外形監視の続けての失敗の数"
		echo "# TYPE aka_probe_consecutive_failures gauge"
		echo "# HELP aka_probe_last_run_seconds 外形監視を最後に動かした時刻"
		echo "# TYPE aka_probe_last_run_seconds gauge"
		for x in primary:18121 secondary:18131; do
			slot=${x%%:*} port=${x##*:}
			t0=$(date +%s.%N)
			one "$slot" "$port"
			rc=$?
			if [ $rc = 0 ]; then ok=1; else ok=0; fi
			t1=$(date +%s.%N)
			dur=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.3f", b - a }')
			fails=$(cat "$state/fails-$slot" 2> /dev/null || echo 0)
			if [ $ok = 1 ]; then fails=0; else fails=$((fails + 1)); fi
			echo "$fails" > "$state/fails-$slot"
			[ $ok = 1 ] || keep "$slot" "$rc" "$dur" "$fails" > /dev/null
			now=$(date +%s)
			echo "aka_probe_success{slot=\"$slot\"} $ok"
			echo "aka_probe_duration_seconds{slot=\"$slot\"} $dur"
			echo "aka_probe_consecutive_failures{slot=\"$slot\"} $fails"
			echo "aka_probe_last_run_seconds{slot=\"$slot\"} $now"
		done
	} > "$tmp"
	chmod 644 "$tmp"
	mv "$tmp" /var/lib/aka-textfile/probe.prom
}

case ${1:-} in
conf) conf ;;
run) run ;;
*) echo "使い方: probe.sh conf|run" >&2; exit 2 ;;
esac
