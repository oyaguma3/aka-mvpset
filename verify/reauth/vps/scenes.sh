#!/usr/bin/env bash
# 仮名と高速再認証の VPS の段（枠 B）の場面の補助。手元から動かす。
#   WORK=<作業場所> TEN=<テナントの名前> ./scenes.sh <段> [引数]
# IMSI は $WORK/accept/imsi（1 行に 1 つ。公開しない）。<SIM> は IMSI の終わりの桁（例 0001）。
# 段:
#   ids [[YYYY-MM-DDT]HH:MM] [SIM]  auth のログから ID の流れを出す（ids.py）。日付をまたぐときは日付つきで
#   wait <HH:MM:SS> [SIM]  その時刻より後の認証が現れるまで待って ids を出す（最長 8 分）。先の時刻は前の日の時刻として読む
#   clear <SIM>            高速再認証の文脈を消す（データ面のコマンド。場面 d）
#   state <SIM> <active|inactive>  画面で radius 側の状態を変える（場面 e）
#   timeout <SIM> <秒>     画面でルールの Session-Timeout を変える（一晩置く前に 3600 へ）
#   api <パス>             aka-radius の管理API を管理面から読む（例 /radius/status、'/radius/usage?date=2026-12-07&limit=1000'）
#   acct [HH:MM]           acct のログの event_id と IMSI（場面 f）
#   vecgen <SIM> [[YYYY-MM-DDT]HH:MM]  aka-vecgen の払い出しの時刻（日本時間に直して出す。高速再認証で増えないこと。場面 c）
#   block [エッジ] [drop|reject]   エッジ（既定 edge-01）のテナントのポートを止める（15 分で自動で戻る。場面 h）。
#                          drop は返事をしない（ホストごと届かない形）、reject は RST を返す（ポートが閉じた形）。届いたパケットはカーネルのログに残す
#   unblock [エッジ]       戻す
#   last <SIM> [周期の秒]  その SIM の最後の認証の時刻と、次の認証し直しの見込み
#   block-before <SIM> [エッジ] [drop|reject] [何秒前]  次の認証し直しの少し前（既定 15 秒前）まで待って止める
#   blocklog [エッジ] [HH:MM]  止めている間に届いたパケット（時刻と TCP の旗）
#   conns [時間]           2 台のエッジのテナントのコンテナの AP の接続の行
#   tcp                    2 台のエッジのテナントのコンテナの、今の TCP 接続
#   via [[YYYY-MM-DDT]HH:MM]  Accounting がどちらのエッジを通ったか（aka-radius から見た送信元）。日付をまたぐときは日付つきで
set -euo pipefail
: "${WORK:?}"
. "$WORK/site.env"
T=$(cd "$(dirname "$0")" && pwd)
ACC=$T/../../acceptance
S5=$T/../../stage5
A=$WORK/accept
TEN=${TEN:-v13}
SSHCFG=$HOME/aka-deploy/ssh_config
RDIR=/opt/aka-radius/deployments
N() { ssh -o ConnectTimeout=15 -F "$SSHCFG" "aka-$1" "${@:2}" < /dev/null; }
Ni() { ssh -o ConnectTimeout=15 -F "$SSHCFG" "aka-$1" "${@:2}"; }
sql() { echo "$1" | Ni mgmt 'cd /opt/aka-ossbss && docker compose exec -T postgres psql -U ossbss -d ossbss -At -v ON_ERROR_STOP=1'; }
imsi() { grep -E "^[0-9]{11}$1\$" "$A/imsi" | head -1; }
mask() { sed -E 's/nas=[0-9a-f:]{17}/nas=<AP>/; s/@[A-Za-z0-9.-]+/@…/g; s/[0-9]{1,3}(\.[0-9]{1,3}){3}/<IP>/g; s/\b([0-9]{6})[0-9]{5}([0-9]{4})\b/\1…\2/g'; }
# logrotate（0 時すぎ）で切り替わるので、圧縮の前の 1 つ前のファイルも続けて読む
logs() { N data "cd $RDIR/logs_on_host && sudo sh -c 'tail -q -n ${2:-20000} \$(ls -t $1.log-* 2> /dev/null | grep -v \\.gz | head -1) $1.log'"; }
authlog() { logs auth "${1:-20000}"; }
ids() { authlog | python3 -I "$T/ids.py" --since "${1:-00:00}" ${2:+--imsi "$2"} | mask; }
PW() { (cd "$WORK" && timeout 300 playwright-cli -s=stage6 "$@" < /dev/null); }
UI() {
	local src=$1 f
	f="$WORK/run-sc-$(basename "$1")"
	shift
	python3 -I - "$src" "$f" "$BASE" "$@" << 'PY'
import sys
src, dst, base, *args = sys.argv[1:]
s = open(src, encoding="utf-8").read().replace("__BASE__", base)
for i, a in enumerate(args, 1):
    s = s.replace(f"__A{i}__", a)
open(dst, "w", encoding="utf-8").write(s)
PY
	PW --raw run-code --filename="$(basename "$f")" 2>&1 | python3 -I -c '
import json, sys
lines = sys.stdin.read().splitlines()
js = [l for l in lines if l.startswith("\"")]
print(json.loads(js[-1]) if js else "\n".join(lines))'
}
port() { sql "SELECT r.port FROM tenant_radsec r JOIN tenants t ON t.id=r.tenant_id WHERE t.name='$TEN' AND t.deleted_at IS NULL"; }

# その SIM の最後の認証（フル認証か高速再認証）の時刻と、次の認証し直しの見込み。周期を与えなければ、最後の 2 回の間隔（100〜140 秒のとき）か 120 秒
last_auth() {
	local i
	i=$(imsi "$1")
	N data "sudo tail -n 6000 $RDIR/logs_on_host/auth.log | grep -F '\"imsi\":\"$i\"' | grep -E '\"event_id\":\"(AUTH_SUCCESS|REAUTH_SUCCESS)\"' | tail -2 | grep -oE '\"time\":\"[^\"]+' | cut -d'\"' -f4" | python3 -I -c '
import datetime as dt, sys
ts = [dt.datetime.fromisoformat(l.strip()[:19]) for l in sys.stdin if l.strip()]
if not ts:
    sys.exit("認証の記録がない")
p = int(sys.argv[1]) if sys.argv[1] else 120
if not sys.argv[1] and len(ts) == 2 and 100 <= (ts[1] - ts[0]).total_seconds() <= 140:
    p = round((ts[1] - ts[0]).total_seconds())
print("最後", ts[-1].strftime("%H:%M:%S"), "周期", p)
print("次の 見込み は", (ts[-1] + dt.timedelta(seconds=p)).strftime("%H:%M:%S"))' "${2:-}"
}
do_block() {
	local e=$1 v p
	case $2 in
	drop) v=drop ;;
	reject) v='reject with tcp reset' ;;
	*) echo "drop か reject" >&2; exit 2 ;;
	esac
	p=$(port)
	N "$e" "sudo systemd-run --quiet --unit=aka-v13-undo --on-active=900 /usr/sbin/nft delete table inet aka_v13 && sudo nft add table inet aka_v13 && sudo nft add chain inet aka_v13 pre '{ type filter hook prerouting priority -300 ; }' && sudo nft add rule inet aka_v13 pre tcp dport $p log prefix '\"aka-v13 \"' counter $v"
	echo "$e のポート $p を止めた（$2。$(date +%T)。15 分で自動で戻る）"
}

case ${1:-} in
ids) ids "${2:-}" "${3:-}" ;;
wait)
	since=${2:?HH:MM:SS}
	at=$(date -d "today $since" +%s)
	[ "$at" -le "$(date +%s)" ] || at=$((at - 86400))
	iso=$(date -d "@$at" +%FT%T)
	for _ in $(seq 1 48); do
		out=$(authlog 4000 | python3 -I "$T/ids.py" --since "$iso" ${3:+--imsi "$3"} 2> /dev/null | grep 'imsi=' || true)
		[ -n "$out" ] && break
		sleep 10
	done
	date '+（%T）'
	echo "${out:-まだ認証がない}" | mask
	;;
clear)
	i=$(imsi "${2:?SIM}")
	N data "cd $RDIR && docker compose exec -T admin aka-radius reauth clear -imsi $i -operator deploy" 2>&1 | mask
	;;
state)
	i=$(imsi "${2:?SIM}")
	UI "$S5/ui/state.js" "$i" radius "${3:?active|inactive}" | mask
	;;
timeout) # timeout <SIM> <秒>
	i=$(imsi "${2:?SIM}")
	UI "$T/ui-session-timeout.js" "$i" "${3:?秒}" | mask
	;;
api)
	Ni mgmt "sudo curl -sS --cert /opt/aka-ossbss/certs/provisioner-client.pem --cacert /opt/aka-ossbss/certs/provisioner-server.pem -H 'X-Operator-Id: deploy' 'https://127.0.0.1:9446/admin/v2${2:?パス}'" < /dev/null
	echo
	;;
acct)
	logs acct 3000 | python3 -I -c '
import json, sys
since = sys.argv[1]
for l in sys.stdin:
    try:
        d = json.loads(l)
    except Exception:
        continue
    t = d.get("time", "")[11:19]
    if t < since or not d.get("event_id", "").startswith(("ACCT_", "USAGE_")):
        continue
    i = str(d.get("imsi", ""))
    print(t, d.get("level"), d["event_id"], "imsi=" + (i[:6] + "…" + i[-4:] if len(i) == 15 else i or "-"),
          "tenant=%s" % d.get("tenant_id", "-"), " ".join("%s=%s" % (k, d[k]) for k in ("reason", "imsi_source", "session_time") if k in d))' "${2:-00:00}"
	;;
vecgen)
	i=$(imsi "${2:?SIM}")
	logs vecgen 5000 | grep -F "\"imsi\":\"$i\"" | python3 -I -c '
import datetime as dt, json, sys
jst = dt.timezone(dt.timedelta(hours=9))
a = sys.argv[1]
since = None
if a:
    since = dt.datetime.fromisoformat(a if "T" in a else dt.datetime.now(jst).strftime("%Y-%m-%dT") + a).replace(tzinfo=jst)
for l in sys.stdin:
    try:
        d = json.loads(l)
        t = dt.datetime.fromisoformat(d["time"].replace("Z", "+00:00")).astimezone(jst)
    except Exception:
        continue
    if since is None or t >= since:
        print(t.strftime("%m-%d %H:%M:%S"), d.get("event_id") or d.get("msg"), "auth_type=%s resync=%s" % (d.get("auth_type", "-"), d.get("resync", "-")))' "${3:-}" | tail -40
	;;
block) # block [エッジ] [drop|reject]
	do_block "${2:-edge-01}" "${3:-drop}"
	;;
unblock)
	e=${2:-edge-01}
	N "$e" "sudo nft list table inet aka_v13 | grep -o 'packets [0-9]*'; sudo nft delete table inet aka_v13 && sudo systemctl stop aka-v13-undo.timer; sudo nft list tables | grep -c aka_v13 || true"
	echo "$e を戻した（$(date +%T)）"
	;;
last)
	last_auth "${2:?SIM}" "${3:-}"
	;;
block-before) # block-before <SIM> [エッジ] [drop|reject] [何秒前]
	read -r _ _ _ nxt <<< "$(last_auth "${2:?SIM}" | tail -1)"
	at=$(($(date -d "$nxt" +%s) - ${5:-15}))
	now=$(date +%s)
	[ "$at" -gt "$now" ] || { echo "次の認証し直しの見込み（$nxt）まで時間がない。次の周期でやり直す" >&2; exit 1; }
	echo "次の認証し直しの見込み $nxt。$(date -d "@$at" +%T) に止める（あと $((at - now)) 秒）"
	until [ "$(date +%s)" -ge "$at" ]; do sleep 1; done
	do_block "${3:-edge-01}" "${4:-drop}"
	;;
blocklog)
	e=${2:-edge-01}
	N "$e" "sudo journalctl -k -o short-precise --since '${3:-1 hour ago}' --no-pager | grep -F 'aka-v13 '" | python3 -I -c '
import re, sys
for l in sys.stdin:
    t = re.search(r"\d\d:\d\d:\d\d\.\d{3}", l)
    f = " ".join(x for x in ("SYN", "ACK", "PSH", "FIN", "RST") if re.search(r"\b%s\b" % x, l))
    sp = re.search(r"SPT=(\d+)", l)
    ln = re.search(r" LEN=(\d+)", l)
    print(t.group(0) if t else "?", "sport=%s" % (sp.group(1) if sp else "?"), "len=%s" % (ln.group(1) if ln else "?"), f)'
	;;
conns)
	for e in edge-01 edge-02; do
		echo "== $e"
		N "$e" "docker logs -t --since ${2:-15m} radsecproxy-$TEN 2>&1 | grep -E 'grp-|lost|closing' | tail -12" \
			| sed -E 's/^([0-9-]+T[0-9:]+)\.[0-9]+Z [A-Z][a-z]+ [A-Z][a-z]+ +[0-9]+ [0-9:]+ [0-9]+:/\1Z/' | mask
	done
	;;
tcp)
	for e in edge-01 edge-02; do
		echo "== $e"
		N "$e" "pid=\$(docker inspect -f '{{.State.Pid}}' radsecproxy-$TEN); sudo nsenter -t \$pid -n ss -tnoH state established | awk '{print \$4, \$5}'" | mask
	done
	;;
via)
	tidv=$(sql "SELECT id FROM tenants WHERE name='$TEN' ORDER BY id DESC LIMIT 1")
	logs acct 3000 | grep -F "\"tenant_id\":$tidv" | python3 -I -c '
import json, sys
since = sys.argv[1]
dated = "T" in since
for l in sys.stdin:
    try:
        d = json.loads(l)
    except Exception:
        continue
    ts = d.get("time", "")
    t = ts[:19] if dated else ts[11:19]
    if t >= since and d.get("event_id", "").startswith("ACCT_"):
        i = str(d.get("imsi", ""))
        print((ts[5:10] + " " if dated else "") + ts[11:19], d["event_id"], "sim=" + i[-4:], "edge=" + {"10.81.0.11": "edge-01", "10.81.0.12": "edge-02"}.get(d.get("src_ip"), str(d.get("src_ip"))))' "${2:-00:00}"
	;;
*)
	sed -n '2,25p' "$0" >&2
	exit 2
	;;
esac
