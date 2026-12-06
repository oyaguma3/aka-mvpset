#!/bin/bash
# 高速再認証の文脈の「規模」を、手元の検証環境（lab.sh）で測る。
#   1. 加入者 200 人を登録し、1 人ずつフル認証して（EAP-AKA と EAP-AKA' を半々）、実物の文脈 1 件の大きさを測る
#   2. 実物と同じ形（キーの名前の長さ、項目の名前、値の長さ、期限、索引）の文脈を、Valkey の中の Lua で 20 万件作り、
#      メモリー・スナップショットと AOF の大きさ・バックアップ・起動し直しの読み込み・管理API /status の時間を測る
#   3. 20 万件あるままで、実物の端末の役（eapaka_test）の高速再認証が 1 回通ることを見る
#
#   export WORK=<作業場所>  RADIUS_ENV_EXTRA='RADIUS_IDENTITY_ISSUE=both'
#   verify/reauth/lab.sh up          # 先に立てておく（発行は both。立てたばかりの環境で動かす）
#   verify/reauth/scale.sh all       # 下の段を順に
#   verify/reauth/lab.sh down
#
# 段（1 つずつでも動く。作った文脈は期限（24 時間）か down で消える）:
#   subs     加入者 N 人（既定 200。IMSI は 440109999201001 から）を両側に登録する
#   auth     1 人ずつ永続 ID のフル認証（奇数番は EAP-AKA、偶数番は EAP-AKA'）
#   one      実物の文脈の大きさ（MEMORY USAGE）・項目の名前と値の長さ・期限を、方式ごとにまとめる
#   fill     作る前のメモリーを記録し、Lua で COUNT 件（既定 200000。IMSI は 440108800000001 から。加入者としては登録しない）作る。
#            作る間だけ、Valkey の自動のスナップショットと AOF の自動の書き直しを止める（理由は fill の中の注釈）
#   check    作った文脈 1 件の MEMORY USAGE と形が、実物と同じことを突き合わせる
#   measure  作った後のメモリー・キーの数・索引・AOF の大きさ（作った直後と、書き直した後）
#   backup   scripts/backup-valkey.sh の時間とスナップショットの大きさ
#   restart  Valkey を起動し直し、読み込みの時間（Valkey のログ）と、その後のメモリー
#   status   管理API GET /status の応答の時間と reauthContextCount
#   reauth   実物の端末の役（加入者 1 番）の高速再認証が通ること
#   restore  参考: scripts/restore-valkey.sh でスナップショットから戻す時間
#   sum      記録した数字のまとめ（増分、1 件あたり、VPS の実測との足し算）
#
# 数字は $WORK/scale/ に 1 行ずつ残す（sum が読む）。鍵の値・ID の値は出さない。
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:?作業場所}
N=${N:-200}
COUNT=${COUNT:-200000}
BATCH=10000
FIRST=440109999201000  # 実物の加入者の IMSI は FIRST+1 から
SYNTH=4401088          # 作る文脈の IMSI の頭（この後に 8 桁の番号）
D=$WORK/scale
mkdir -p "$D"

lab() { "$T/lab.sh" "$@"; }
vk() { lab valkey "$@" | tr -d '\r'; }
step() { echo "== $*"; }
put() { echo "$2" > "$D/$1"; } # 数字を名前つきで残す
get() { cat "$D/$1" 2> /dev/null || echo 0; }
info() { vk INFO "$1" | sed -n "s/^$2:\(.*\)/\1/p"; } # <節> <項目>
mib() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1048576 }'; }
secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", b - a }'; }
snapshot() { # <名前>: メモリーとキーの数を残す
	put "$1.used" "$(info memory used_memory)"
	put "$1.rss" "$(info memory used_memory_rss)"
	put "$1.dataset" "$(info memory used_memory_dataset)"
	put "$1.keys" "$(vk DBSIZE)"
	echo "$1: used_memory $(mib "$(get "$1.used")") MiB、used_memory_rss $(mib "$(get "$1.rss")") MiB、キー $(get "$1.keys")"
}
aofwait() { until [ "$(info persistence aof_rewrite_in_progress)" = 0 ] && [ "$(info persistence aof_rewrite_scheduled)" = 0 ] && [ "$(info persistence rdb_bgsave_in_progress)" = 0 ]; do sleep 1; done; }
aofsize() { lab rc exec -T valkey sh -c 'du -sb /data/appendonlydir | cut -f1' | tr -d '\r'; }

# ARGV の IMSI の文脈を読み、1 件ごとに「方式・キーの長さ・MEMORY USAGE・期限・項目=値の長さ・作り・IMSI のキーの長さと大きさと値の長さと期限と作り・
# 索引にあるか」を返す（IMSI のキーから再認証 ID を引く。値そのものは返さない）
LUA_ONE='
local out = {}
for _, imsi in ipairs(ARGV) do
  local ik = "reauth:imsi:" .. imsi
  local rid = redis.call("GET", ik)
  if rid then
    local k = "reauth:" .. rid
    local f = redis.call("HGETALL", k)
    local lens, eap = {}, ""
    for i = 1, #f, 2 do
      lens[#lens + 1] = f[i] .. "=" .. string.len(f[i + 1])
      if f[i] == "eap_type" then eap = f[i + 1] end
    end
    out[#out + 1] = { eap, string.len(k), redis.call("MEMORY", "USAGE", k), redis.call("TTL", k), table.concat(lens, " "),
      redis.call("OBJECT", "ENCODING", k), string.len(ik), redis.call("MEMORY", "USAGE", ik), redis.call("STRLEN", ik), redis.call("TTL", ik),
      redis.call("OBJECT", "ENCODING", ik), redis.call("ZSCORE", "reauth:index", imsi) and 1 or 0 }
  end
end
return cjson.encode(out)
'
# 実物と同じ形の文脈を作る。ARGV: 始めの番号、件数、今の時刻（Unix 秒）、期限（秒）、IMSI の頭、乱数の種。
# 項目の名前と順は internal/reauth の Put と同じ。値は長さだけを合わせた乱数（鍵は包んだ鍵と同じ長さの base64 の文字。開けない）。
# 奇数番は EAP-AKA（再認証 ID の頭 4、keys 108 文字）、偶数番は EAP-AKA'（頭 8、keys 146 文字）
LUA_FILL='
local b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local url = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local function rnd(chars, n)
  local t = {}
  for i = 1, n do
    local j = math.random(1, 64)
    t[i] = string.sub(chars, j, j)
  end
  return table.concat(t)
end
math.randomseed(tonumber(ARGV[6]))
local first, count, now, ttl = tonumber(ARGV[1]), tonumber(ARGV[2]), tonumber(ARGV[3]), tonumber(ARGV[4])
for n = first, first + count - 1 do
  local imsi = ARGV[5] .. string.format("%08d", n)
  local prefix, eap, klen = "4", "23", 108
  if n % 2 == 0 then prefix, eap, klen = "8", "50", 146 end
  local id = prefix .. rnd(url, 22)
  redis.call("HSET", "reauth:" .. id, "imsi", imsi, "eap_type", eap, "keys", rnd(b64, klen), "counter", "1", "count", "0",
    "tenant_id", "42", "rule_index", "0", "full_auth_at", tostring(now))
  redis.call("EXPIRE", "reauth:" .. id, ttl)
  redis.call("SET", "reauth:imsi:" .. imsi, id, "EX", ttl)
  redis.call("ZADD", "reauth:index", now + ttl, imsi)
end
return count
'
summarize_one() { # LUA_ONE の出力を方式ごとにまとめる
	python3 -I -c '
import json, sys
rows = json.loads(sys.stdin.read() or "[]")
names = {"23": "EAP-AKA", "50": "EAP-AKA" + chr(39)}
def rng(v):
    return str(min(v)) if min(v) == max(v) else f"{min(v)}〜{max(v)}"
out = {}
for eap in ("23", "50"):
    r = [x for x in rows if x[0] == eap]
    if not r:
        continue
    out[eap] = {"ctx": sorted({x[2] for x in r}), "imsikey": sorted({x[7] for x in r}), "fields": sorted({x[4] for x in r})}
    print(f"{names[eap]}: {len(r)} 件")
    print(f"  reauth:<再認証 ID>（Hash。キーの名前 {rng([x[1] for x in r])} 文字、作り {sorted({x[5] for x in r})}）: MEMORY USAGE {rng([x[2] for x in r])} バイト、期限の残り {rng([x[3] for x in r])} 秒")
    for f in sorted({x[4] for x in r}):
        print(f"    項目=値の長さ: {f}")
    print(f"  reauth:imsi:<IMSI>（String。キーの名前 {rng([x[6] for x in r])} 文字、値 {rng([x[8] for x in r])} 文字、作り {sorted({x[10] for x in r})}）: MEMORY USAGE {rng([x[7] for x in r])} バイト、期限の残り {rng([x[9] for x in r])} 秒")
    print(f"  索引 reauth:index にある: {sum(x[11] for x in r)} 件")
json.dump(out, open(sys.argv[1], "w"))
' "$1"
}

subs() {
	step "subs: 加入者 $N 人を両側に登録する"
	ok=0
	for i in $(seq 1 "$N"); do
		[ "$(IMSI=$((FIRST + i)) lab sub | grep -cE ' (201|409)$')" = 2 ] && ok=$((ok + 1))
	done
	echo "登録できた（か登録済みの）加入者: $ok / $N"
	[ "$ok" = "$N" ]
}
auth() {
	step "auth: 1 人ずつ永続 ID のフル認証（奇数番は EAP-AKA、偶数番は EAP-AKA'）"
	ok=0
	for i in $(seq 1 "$N"); do
		c=reauth_1_issue
		[ $((i % 2)) = 0 ] && c=reauth_9_issue_aka_prime
		IMSI=$((FIRST + i)) lab run scale 13812 "$T/cases/$c.yaml" | grep -q '^exit 0' && ok=$((ok + 1))
	done
	echo "フル認証が通った（仮名と再認証 ID を受け取った）: $ok / $N"
	echo "auth のログ: REAUTH_ISSUED $(lab rc logs --no-color auth 2> /dev/null | grep -c '"event_id":"REAUTH_ISSUED"')、WARN・ERROR $(lab rc logs --no-color auth 2> /dev/null | grep -cE '"level":"(WARN|ERROR)"')"
	[ "$ok" = "$N" ]
}
one() {
	step "one: 実物の文脈 1 件の大きさ（加入者 $N 人の分）"
	# shellcheck disable=SC2046
	vk EVAL "$LUA_ONE" 0 $(seq $((FIRST + 1)) $((FIRST + N))) | summarize_one "$D/real.json"
	echo "索引 reauth:index: 要素 $(vk ZCARD reauth:index)、作り $(vk OBJECT ENCODING reauth:index)、MEMORY USAGE $(vk MEMORY USAGE reauth:index SAMPLES 0) バイト"
	echo "設定: hash-max-listpack-value $(vk CONFIG GET hash-max-listpack-value | tail -1)（値がこれより長い項目があると、Hash は hashtable の作りになる）"
}
fill() {
	step "fill: 実物と同じ形の文脈を $COUNT 件作る"
	aofwait
	snapshot before
	put before.index "$(vk ZCARD reauth:index)"
	put before.aof "$(aofsize)"
	# 作る間は、自動のスナップショットと AOF の自動の書き直しを止める。スナップショットや書き直しの子プロセスがある間に作った Hash は、
	# Valkey が表の広げ方を変えるので MEMORY USAGE が 64 バイト小さくなり、実物（676・753 バイト）と大きさがそろわない（起動し直すと大きいほうにそろう）。
	# 大きいほうにそろえて測る。設定は作った後に戻す
	save_cfg=$(vk CONFIG GET save | tail -1)
	pct_cfg=$(vk CONFIG GET auto-aof-rewrite-percentage | tail -1)
	vk CONFIG SET save "" > /dev/null
	vk CONFIG SET auto-aof-rewrite-percentage 0 > /dev/null
	forks=$(info stats total_forks)
	t0=$(date +%s.%N)
	made=0
	while [ "$made" -lt "$COUNT" ]; do
		n=$((COUNT - made < BATCH ? COUNT - made : BATCH))
		r=$(vk EVAL "$LUA_FILL" 0 $((made + 1)) "$n" "$(date +%s)" 86400 "$SYNTH" $((made + 1 + $(date +%s))))
		[ "$r" = "$n" ] || {
			echo "作れない: $r" >&2
			return 1
		}
		made=$((made + n))
	done
	put fill.secs "$(secs "$t0" "$(date +%s.%N)")"
	put fill.count "$COUNT"
	echo "作った: $made 件、$(get fill.secs) 秒"
	snapshot after
	put after.aof.raw "$(aofsize)"
	echo "作る間に走った子プロセス（スナップショット・AOF の書き直し）: $(($(info stats total_forks) - forks))"
	vk CONFIG SET save "$save_cfg" > /dev/null
	vk CONFIG SET auto-aof-rewrite-percentage "$pct_cfg" > /dev/null
	echo "設定を戻した: save \"$(vk CONFIG GET save | tail -1)\"、auto-aof-rewrite-percentage $(vk CONFIG GET auto-aof-rewrite-percentage | tail -1)"
}
check() {
	step "check: 作った文脈と実物の突き合わせ"
	# 作ったもののうち、始めの 10 件と終わりの 10 件
	# shellcheck disable=SC2046
	vk EVAL "$LUA_ONE" 0 $(for n in $(seq 1 10) $(seq $(($(get fill.count) - 9)) "$(get fill.count)"); do printf '%s%08d ' "$SYNTH" "$n"; done) | summarize_one "$D/synth.json"
	python3 -I -c '
import json, sys
real, synth = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
ok = True
for eap, name in (("23", "EAP-AKA"), ("50", "EAP-AKA" + chr(39))):
    same = eap in real and eap in synth and all(real[eap][k] == synth[eap][k] for k in ("ctx", "imsikey", "fields"))
    ok = ok and same
    print(("PASS" if same else "FAIL"), f"{name}: 作った文脈の MEMORY USAGE（Hash と IMSI のキー）と、項目の名前・値の長さが、実物と同じ")
sys.exit(0 if ok else 1)
' "$D/real.json" "$D/synth.json"
}
measure() {
	step "measure: 作った後のメモリーとファイルの大きさ"
	echo "索引 reauth:index: 要素 $(vk ZCARD reauth:index)、作り $(vk OBJECT ENCODING reauth:index)、MEMORY USAGE $(vk MEMORY USAGE reauth:index SAMPLES 0) バイト"
	put after.index.bytes "$(vk MEMORY USAGE reauth:index SAMPLES 0)"
	put after.index "$(vk ZCARD reauth:index)"
	echo "AOF（/data/appendonlydir）: 作る前 $(mib "$(get before.aof)") MiB、作った直後 $(mib "$(get after.aof.raw)") MiB（書き直す前。コマンドの並びのまま）"
	aofwait
	vk BGREWRITEAOF > /dev/null
	sleep 1
	aofwait
	put after.aof "$(aofsize)"
	echo "AOF: 書き直した後 $(mib "$(get after.aof)") MiB"
	echo "メモリーの細目: dataset $(mib "$(info memory used_memory_dataset)") MiB、overhead $(mib "$(info memory used_memory_overhead)") MiB、断片化の比 $(info memory mem_fragmentation_ratio)、maxmemory $(mib "$(info memory maxmemory)") MiB"
}
backup() {
	step "backup: scripts/backup-valkey.sh"
	mkdir -p "$WORK/backup"
	t0=$(date +%s.%N)
	lab backup radius "$WORK/backup/scale-radius.rdb" > /dev/null 2>&1 || return 1
	put backup.secs "$(secs "$t0" "$(date +%s.%N)")"
	put backup.bytes "$(stat -c %s "$WORK/backup/scale-radius.rdb")"
	echo "バックアップ: $(get backup.secs) 秒、スナップショット $(mib "$(get backup.bytes)") MiB（$(get backup.bytes) バイト）"
	echo "  スナップショットを書く間の fork: $(info stats latest_fork_usec) マイクロ秒、書き込みの写し（COW）: $(mib "$(info persistence rdb_last_cow_size)") MiB"
}
restart() {
	step "restart: Valkey を起動し直して、読み込みの時間を見る"
	sleep 1
	t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	t0=$(date +%s.%N)
	lab rc restart valkey > /dev/null 2>&1
	until [ "$(vk PING 2> /dev/null)" = PONG ]; do sleep 0.2; done
	put restart.secs "$(secs "$t0" "$(date +%s.%N)")"
	echo "起動し直しを始めてから PING に応えるまで: $(get restart.secs) 秒（止める時間を含む）"
	lab rc logs --no-color --since "$t" valkey 2> /dev/null | grep -E 'DB loaded|Reading RDB|Done loading' | sed 's/^.*[*#] /  Valkey のログ: /'
	put restart.load "$(lab rc logs --no-color --since "$t" valkey 2> /dev/null | sed -n 's/.*DB loaded from append only file: \([0-9.]*\) seconds.*/\1/p' | tail -1)"
	until lab rapi GET /status 2> /dev/null | grep -q reauthContextCount; do sleep 1; done
	snapshot restarted
}
status() {
	step "status: 管理API GET /status"
	R=$WORK/radius/deployments
	for i in 1 2 3 4 5; do
		curl -sS --cacert "$R/certs/admin/server.pem" --cert "$WORK/pki/prov.pem" --key "$WORK/pki/prov.key" -H X-Operator-Id:reauth \
			-o "$D/status.json" -w '%{time_total}\n' https://localhost:9444/admin/v2/status
	done > "$D/status.times"
	put status.count "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["reauthContextCount"])' "$D/status.json")"
	echo "応答の時間（5 回。秒）: $(tr '\n' ' ' < "$D/status.times")"
	echo "reauthContextCount: $(get status.count)（実物 $(get before.index) ＋ 作った $(get fill.count)）"
	[ "$(get status.count)" = $(($(get before.index) + $(get fill.count))) ]
}
reauth() {
	step "reauth: 実物の端末の役（加入者 1 番。EAP-AKA）の高速再認証"
	out=$(IMSI=$((FIRST + 1)) lab run scale-reauth 13812 "$T/cases/reauth_2_use.yaml")
	echo "$(echo "$out" | sed -n 's/^\(exit [0-9]*\).*/\1/p') failures=$(sed -n 's/.*failures="\([0-9]*\)".*/\1/p' "$WORK/run/scale-reauth/report.xml" | head -1) auth_type=$(sed -n 's/.*auth_type=\([a-z]*\).*/\1/p' "$WORK/run/scale-reauth/trace.log" | tail -1)"
	echo "auth のログ: REAUTH_SUCCESS $(lab rc logs --no-color auth 2> /dev/null | grep -c '"event_id":"REAUTH_SUCCESS"')"
	echo "$out" | grep -q '^exit 0'
}
restore() {
	step "restore（参考）: scripts/restore-valkey.sh でスナップショットから戻す"
	t0=$(date +%s.%N)
	lab restore radius "$WORK/backup/scale-radius.rdb" > /dev/null 2>&1 || return 1
	put restore.secs "$(secs "$t0" "$(date +%s.%N)")"
	echo "戻して auth・acct・admin が起動し終えるまで: $(get restore.secs) 秒、キー $(vk DBSIZE)、reauthContextCount $(lab rapi GET /status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["reauthContextCount"])')"
}
sum() {
	step "sum: まとめ"
	python3 -I - "$D" << 'PYEOF'
import sys

d = sys.argv[1]


def g(name):
    try:
        return float(open(f"{d}/{name}").read().strip() or 0)
    except (OSError, ValueError):
        return 0.0


mib = 1048576
n = g("fill.count")
used = g("after.used") - g("before.used")
rss = g("after.rss") - g("before.rss")
print("作った文脈: %d 件（%.1f 秒）。キーの数 %d → %d" % (n, g("fill.secs"), g("before.keys"), g("after.keys")))
print("used_memory: %.1f → %.1f MiB（増分 %.1f MiB。1 件あたり %.0f バイト）" % (g("before.used") / mib, g("after.used") / mib, used / mib, used / max(n, 1)))
print("used_memory_rss: %.1f → %.1f MiB（増分 %.1f MiB）" % (g("before.rss") / mib, g("after.rss") / mib, rss / mib))
if g("restarted.used"):
    print("起動し直した後: used_memory %.1f MiB（作る前との差 %.1f MiB）、used_memory_rss %.1f MiB"
          % (g("restarted.used") / mib, (g("restarted.used") - g("before.used")) / mib, g("restarted.rss") / mib))
print("索引 reauth:index: %.1f MiB（%d 要素。1 要素あたり %.0f バイト）" % (g("after.index.bytes") / mib, g("after.index"), g("after.index.bytes") / max(g("after.index"), 1)))
print("スナップショット（RDB）: %.1f MiB、AOF（書き直した後）: %.1f MiB、AOF（作った直後）: %.1f MiB" % (g("backup.bytes") / mib, g("after.aof") / mib, g("after.aof.raw") / mib))
print("バックアップの台本: %.1f 秒、起動し直しの読み込み（Valkey のログ）: %.3f 秒、起動し直して PING まで: %.1f 秒" % (g("backup.secs"), g("restart.load"), g("restart.secs"))
      + ("、戻しの台本（参考）: %.1f 秒" % g("restore.secs") if g("restore.secs") else ""))
# VPS の規模の試験の実測（概要 §18.14・§20.6）: aka-radius の Valkey は、加入者 20 万で 94 MiB、24 時間のセッション約 27 万件があるときの最大 230 MiB
for label, base in (("加入者 20 万だけ", 94), ("セッション約 27 万件があるときの最大", 230)):
    total = base + used / mib
    print("VPS の実測 %d MiB（%s）＋ 文脈の増分 %.1f MiB ＝ %.1f MiB（%.0f MB。maxmemory 1 GB の %.0f%%）" % (base, label, used / mib, total, total * mib / 1e6, total / 1024 * 100))
total = 230 + used / mib
print(("合格" if total * mib / 1e6 <= 700 else "不合格") + ": 基準は 700 MB（%d MiB。maxmemory 1 GB の 70%% の目安）以内" % round(700e6 / mib))
PYEOF
}

case ${1:?段（all・subs・auth・one・fill・check・measure・backup・restart・status・reauth・restore・sum）} in
all)
	subs && auth && one && fill && check && measure && backup && restart && status && reauth && restore && sum
	;;
subs | auth | one | fill | check | measure | backup | restart | status | reauth | restore | sum) "$1" ;;
*)
	echo "段は all・subs・auth・one・fill・check・measure・backup・restart・status・reauth・restore・sum" >&2
	exit 2
	;;
esac
