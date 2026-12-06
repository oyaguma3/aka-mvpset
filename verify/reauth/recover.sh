#!/bin/bash
# 仮名認証と高速再認証の「復旧」の場面を、手元の検証環境（lab.sh）で確かめる。
# Valkey のバックアップと戻しは、ノードの台本（aka-radius・aka-vecgen の scripts/backup-valkey.sh・restore-valkey.sh）を
# lab.sh の backup・restore の段を通して使う（この検証環境の compose のプロジェクトにだけ当たる）。
#
#   export WORK=<作業場所>  RADIUS_ENV_EXTRA='RADIUS_IDENTITY_ISSUE=both'
#   verify/reauth/lab.sh up          # 先に立てておく（発行は both）
#   verify/reauth/recover.sh all     # prep と R1〜R5 を順に（1 つずつなら prep・r1・r2・r3・r4・r5）
#   verify/reauth/lab.sh down
#
# 端末の役（eapaka_test）は 2 つ。持っている仮名と再認証 ID は $WORK/run/ids.json に残り、サーバーの側を戻しても変わらない。
#   A（IMSI の末尾 1。EAP-AKA）:  永続 ID を求められたら返す（permanent_id_policy: always）
#   B（IMSI の末尾 2。EAP-AKA'）: 仮名を持っているときは永続 ID を返さない（permanent_id_policy: conservative。R4 だけで使う）
#
# 場面（どれも、前の場面の後の状態から続けて動く。1 つだけ動かすときは prep を先に）:
#   r1  バックアップ → A がフル認証で仮名と再認証 ID を受け取る → aka-radius の Valkey だけを戻す
#       → 再認証 ID で始めると文脈がなく（no_context）フル認証になり、仮名は読めて通る
#   r2  A が文脈を持った状態でバックアップ → 高速再認証を 2 回 → 戻す（古い文脈が戻る）
#       → A の新しい再認証 ID はフル認証で通り、その後に古い文脈は残らない
#   r3  aka-radius・aka-vecgen の Valkey の写しと、仮名の鍵のファイルの写しを取る → 認証を 1 回進める
#       → 両方の Valkey のボリュームと鍵のファイルを消す → 鍵のファイルと両方の Valkey を戻す → A が持っている仮名で通る
#   r4  鍵のファイルを新しい鍵（別の印）だけにして読み直す → B は拒否（AKA-Client-Error）、A は永続 ID を返して通る
#       → 終わりに、前の鍵の行を戻すと B も持っていた仮名で通ることを見る
#   r5  発行の設定が both のまま鍵のファイルがないと auth が起動しないこと、戻すと起動すること
#
# 出力の各行は「PASS/FAIL <場面> <確かめたこと>」と、その間の auth のログの event_id（と reason など）の並び。
# 鍵の値・仮名・再認証 ID は出さない。FAIL が 1 つでもあれば終了コード 1。
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:?作業場所}
R=$WORK/radius/deployments
B=$WORK/backup
A_IMSI=440109999200001
B_IMSI=440109999200002
KEYS=$R/pseudonym/keys
fails=0

lab() { "$T/lab.sh" "$@"; }
vk() { lab valkey "$@" | tr -d '\r'; }
step() { echo "== $*"; }
now() { # ログを切る時刻（秒の単位なので、前の行が同じ秒に入らないよう 1 秒おく）
	sleep 1
	date -u +%Y-%m-%dT%H:%M:%SZ
}
check() { # <場面> <確かめたこと> <条件のコマンド...>
	local scene=$1 what=$2
	shift 2
	if "$@"; then echo "PASS $scene $what"; else
		echo "FAIL $scene $what"
		fails=$((fails + 1))
	fi
}
eq() { [ "$1" = "$2" ]; }
ne() { [ "$1" != "$2" ]; }

# 端末の役でケースを 1 つ流し、「exit <終了コード> failures=<数> auth_type=<full|reauth|->」を返す
auth() { # <IMSI> <名前> <ケース> [ポート]
	local out
	out=$(IMSI=$1 lab run "$2" "${4:-13812}" "$T/cases/$3.yaml" | sed -n 's/^exit \([0-9]*\).*/\1/p')
	echo "exit ${out:-?} failures=$(sed -n 's/.*failures="\([0-9]*\)".*/\1/p' "$WORK/run/$2/report.xml" 2> /dev/null | head -1) auth_type=$(sed -n 's/.*auth_type=\([a-z]*\).*/\1/p' "$WORK/run/$2/trace.log" | tail -1 | grep . || echo -)"
}
# auth のログのうち、<時刻> より後の認証の流れに関わる行を「event_id 項目=値 ...」に縮めて出す（ID と IMSI の値は出さない）
events() { # <時刻（RFC 3339）> [サービス]
	lab rc logs --no-color --since "$1" "${2:-auth}" 2> /dev/null | python3 -I -c '
import json, sys
keep = ("reason", "requested", "identity_type", "key_indicator", "issuing_indicator", "count", "error_code", "eap_type", "counter", "reauth_count", "identity_issue")
skip = {"PKT_RECV", "EAP_IDENTITY_RECEIVED", "EAP_CHALLENGE_SENT"}
for line in sys.stdin:
    i = line.find("{")
    if i < 0:
        continue
    try:
        d = json.loads(line[i:])
    except ValueError:
        continue
    e = d.get("event_id")
    if not e or e in skip:
        continue
    print("   ", d.get("level", ""), e, " ".join(f"{k}={d[k]}" for k in keep if k in d))
'
}
# <時刻> より後の auth のログに、event_id（と任意で "項目":"値" の形の並び）の行があるか
logged() { # <時刻> <event_id> [grep -E の式]
	lab rc logs --no-color --since "$1" auth 2> /dev/null | grep "\"event_id\":\"$2\"" | grep -qE "${3:-.}"
}
# その IMSI の文脈（Hash）の数。小さな検証環境なので全部のキーを見る
contexts_of() {
	local n=0 k
	for k in $(vk --scan --pattern 'reauth:[48]*'); do
		[ "$(vk HGET "$k" imsi)" = "$1" ] && n=$((n + 1))
	done
	echo "$n"
}
hup() { # auth と acct に鍵のファイルを読み直させる（SIGHUP の後の up -d は、手で止めた印を消すため。運用ガイド 13.3）
	lab rc kill -s HUP auth acct > /dev/null 2>&1
	lab rc up -d --no-build --wait auth acct > /dev/null 2>&1
}

prep() {
	step "prep: 加入者 A・B を両側に登録する（登録済みなら 409）"
	mkdir -p "$B"
	chmod 700 "$B"
	lab sub | tail -2
	IMSI=$B_IMSI lab sub | tail -2
	lab rc logs --no-color auth 2> /dev/null | grep -o '"identity_issue":"[a-z]*"' | tail -1
}

r1() {
	step "R1: バックアップの後に受け取った仮名と再認証 ID を持つ端末と、Valkey を戻した aka-radius"
	lab rapi DELETE "/subscribers/$A_IMSI/reauth" > /dev/null # 写しに A の文脈が入らないようにする（やり直しのため）
	lab backup radius "$B/r1-radius.rdb" > /dev/null 2>&1
	check R1 "aka-radius の Valkey の写しを取った" test -s "$B/r1-radius.rdb"
	res=$(auth $A_IMSI r1-full reauth_1_issue)
	check R1 "写しの後: A が永続 ID のフル認証で仮名と再認証 ID を受け取る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R1 "戻す前: A の文脈がある" eq "$(vk EXISTS "reauth:imsi:$A_IMSI")" 1
	t=$(now)
	lab restore radius "$B/r1-radius.rdb" > /dev/null 2>&1
	check R1 "aka-radius の Valkey だけを戻した。A の文脈はない" eq "$(vk EXISTS "reauth:imsi:$A_IMSI")" 0
	res=$(auth $A_IMSI r1-reauth reauth_falls_to_full)
	check R1 "A が再認証 ID で始めると、仮名か永続 ID を求められ、フル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R1 "ログ: REAUTH_FALLBACK の reason が no_context" logged "$t" REAUTH_FALLBACK '"reason":"no_context"'
	check R1 "ログ: 仮名を読めた（PSEUDONYM_ACCEPTED）" logged "$t" PSEUDONYM_ACCEPTED
	check R1 "ログ: 再同期は起きない（aka-vecgen は戻していない）" eq "$(lab rc logs --no-color --since "$t" auth 2> /dev/null | grep -c EAP_RESYNC_CHALLENGE)" 0
	events "$t"
}

r2() {
	step "R2: 文脈を持った状態の写しに戻すと、古い文脈が戻る。次のフル認証で置き換わる"
	old=$(vk GET "reauth:imsi:$A_IMSI")
	if [ -z "$old" ]; then # R1 を飛ばしたとき
		auth $A_IMSI r2-full reauth_1_issue > /dev/null
		old=$(vk GET "reauth:imsi:$A_IMSI")
	fi
	check R2 "写しの前: A の文脈がある" test -n "$old"
	lab backup radius "$B/r2-radius.rdb" > /dev/null 2>&1
	res=$(auth $A_IMSI r2-reauth1 reauth_2_use)
	check R2 "写しの後: 高速再認証 1 回目（$res）" eq "$res" "exit 0 failures=0 auth_type=reauth"
	res=$(auth $A_IMSI r2-reauth2 reauth_3_chain)
	check R2 "写しの後: 高速再認証 2 回目（$res）" eq "$res" "exit 0 failures=0 auth_type=reauth"
	cur=$(vk GET "reauth:imsi:$A_IMSI")
	check R2 "戻す前: A の再認証 ID は写しのときと違う" ne "$cur" "$old"
	t=$(now)
	lab restore radius "$B/r2-radius.rdb" > /dev/null 2>&1
	check R2 "戻した後: 写しのときの文脈が戻っている（IMSI のキーと文脈）" eq "$(vk GET "reauth:imsi:$A_IMSI") $(vk EXISTS "reauth:$old")" "$old 1"
	check R2 "戻した後: 端末が持つ新しい再認証 ID の文脈はない" eq "$(vk EXISTS "reauth:$cur")" 0
	res=$(auth $A_IMSI r2-after reauth_falls_to_full)
	check R2 "A が新しい再認証 ID で始めると、フル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R2 "ログ: REAUTH_FALLBACK の reason が no_context" logged "$t" REAUTH_FALLBACK '"reason":"no_context"'
	new=$(vk GET "reauth:imsi:$A_IMSI")
	check R2 "フル認証の後: 戻っていた古い文脈は消えている" eq "$(vk EXISTS "reauth:$old")" 0
	check R2 "フル認証の後: A の文脈は新しい 1 つだけ（IMSI のキー・索引も）" eq "$(contexts_of $A_IMSI) $(vk EXISTS "reauth:$new") $(vk ZSCORE reauth:index $A_IMSI | grep -c .)" "1 1 1"
	res=$(auth $A_IMSI r2-next reauth_2_use)
	check R2 "その次は高速再認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=reauth"
	events "$t"

	# 参考（合否にしない）: 写しの後に使い終えた再認証 ID は、戻すと文脈ごと戻る。端末の役にその ID をもう一度使わせて、どうなるかを記録する
	lab backup radius "$B/r2b-radius.rdb" > /dev/null 2>&1
	res=$(auth $A_IMSI r2-used reauth_3_chain)
	t=$(now)
	lab restore radius "$B/r2b-radius.rdb" > /dev/null 2>&1
	echo "INFO R2 参考: 写し → 高速再認証 1 回（$res）→ 戻す → 使い終えた再認証 ID をもう一度使う: $(auth $A_IMSI r2-reuse recover_reuse_after_restore)"
	events "$t" | grep -E 'REAUTH_|AUTH_SUCCESS|EAP_FULLAUTH'
}

r3() {
	step "R3: データ面を作り直す（両方の Valkey のボリュームと鍵のファイルを消して、写しから戻す）"
	lab backup vecgen "$B/r3-vecgen.rdb" > /dev/null 2>&1
	lab backup radius "$B/r3-radius.rdb" > /dev/null 2>&1
	(umask 077 && cp "$KEYS" "$B/r3-keys")
	check R3 "両方の Valkey の写しと、鍵のファイルの写しを取った" test -s "$B/r3-vecgen.rdb" -a -s "$B/r3-radius.rdb" -a -s "$B/r3-keys"
	res=$(auth $A_IMSI r3-advance pseudonym_2_use)
	check R3 "写しの後: A が仮名でフル認証を 1 回進める（aka-vecgen の SQN が進み、A は次の仮名を持つ。$res）" eq "$res" "exit 0 failures=0 auth_type=full"

	lab rc down -v > /dev/null 2>&1
	lab vc down -v > /dev/null 2>&1
	rm -f "$KEYS"
	check R3 "両方の compose を down -v で消した（Valkey のボリュームがない）。鍵のファイルも消した" eq "$(docker volume ls -q | grep -cE '^reauth(radius|vecgen)_') $(test -e "$KEYS" && echo 1 || echo 0)" "0 0"

	t0=$(date +%s)
	cp "$B/r3-keys" "$KEYS"
	chmod 644 "$KEYS" # 手元には sudo がないので、コンテナ（UID 65532）が読めるようにする（lab.sh と同じ）
	lab vc up -d --no-build --wait --wait-timeout 120 > /dev/null 2>&1
	lab rc up -d --no-build --wait --wait-timeout 180 > /dev/null 2>&1
	check R3 "鍵のファイルを写しから戻し、空の Valkey で両方を起動した（加入者 0）" eq "$(lab rapi GET /status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["subscriberCount"])')" 0
	lab restore vecgen "$B/r3-vecgen.rdb" > /dev/null 2>&1
	lab restore radius "$B/r3-radius.rdb" > /dev/null 2>&1
	t=$(now)
	echo "    消した後、鍵のファイルを置いてから両方を戻して起動し終えるまで $(($(date +%s) - t0)) 秒"
	check R3 "両方を戻した（aka-radius の加入者 2・RADIUS クライアント 3）" eq "$(lab rapi GET /status | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["subscriberCount"], d["clientCount"])')" "2 3"
	check R3 "auth・acct が鍵のファイルを読んだ（PSEUDONYM_KEYS_LOADED）" eq "$(lab rc logs --no-color auth acct 2> /dev/null | grep -c PSEUDONYM_KEYS_LOADED | awk '{print ($1 >= 2)}')" 1
	res=$(auth $A_IMSI r3-after pseudonym_2_use)
	check R3 "A が持っている仮名（写しの後に受け取ったもの）で始めると、フル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R3 "ログ: 仮名を読めた（PSEUDONYM_ACCEPTED）" logged "$t" PSEUDONYM_ACCEPTED
	echo "    再同期（EAP_RESYNC_CHALLENGE）の回数: $(lab rc logs --no-color --since "$t" auth 2> /dev/null | grep -c EAP_RESYNC_CHALLENGE)"
	res=$(auth $A_IMSI r3-next reauth_2_use)
	check R3 "その次は高速再認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=reauth"
	events "$t"
}

r4() {
	step "R4: 鍵を失って、新しい鍵（別の印）で始める"
	# A（EAP-AKA）と B（EAP-AKA'）が、前の鍵の仮名と、前の鍵で包んだ文脈の再認証 ID を持つ状態にする
	res=$(auth $A_IMSI r4-a-issue reauth_1_issue)
	check R4 "前の鍵で: A がフル認証で仮名と再認証 ID を受け取る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	res=$(auth $B_IMSI r4-b-issue reauth_9_issue_aka_prime)
	check R4 "前の鍵で: B がフル認証で仮名と再認証 ID を受け取る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	(umask 077 && cp "$KEYS" "$B/r4-keys-old")
	oldind=$(sed -n 's/^\([0-9]*\)=.*/\1/p' "$KEYS" | tail -1)
	newind=$(((oldind + 1) % 16))
	# 鍵のファイルの中身を、新しい鍵 1 行だけに入れ替える（前の鍵は失ったことにする。写しは最後に戻すために取ってある）
	lab rc exec -T auth aka-radius pseudonym-key gen -indicator "$newind" > "$WORK/keys.new" && cat "$WORK/keys.new" > "$KEYS" && rm -f "$WORK/keys.new"
	t=$(now)
	hup
	check R4 "鍵のファイルを新しい鍵（印 $newind）だけにして、auth と acct に読み直させた" logged "$t" PSEUDONYM_KEYS_RELOADED "\"count\":1,\"issuing_indicator\":$newind"
	lab rc logs --no-color --since "$t" auth acct 2> /dev/null | grep -c PSEUDONYM_KEYS_RELOADED | sed 's/^/    PSEUDONYM_KEYS_RELOADED（auth と acct）: /'

	step "R4-1: 永続 ID を返さない端末の役 B が、再認証 ID で始める"
	t=$(now)
	res=$(auth $B_IMSI r4-b-reauth recover_no_permanent_reauth)
	check R4 "B は拒否される（$res）" eq "$res" "exit 0 failures=0 auth_type=-"
	check R4 "ログ: 文脈を開けない（REAUTH_FALLBACK の reason が unreadable）" logged "$t" REAUTH_FALLBACK '"reason":"unreadable"'
	check R4 "ログ: 仮名を読めない（PSEUDONYM_UNREADABLE の reason が unknown_key）" logged "$t" PSEUDONYM_UNREADABLE '"reason":"unknown_key"'
	check R4 "ログ: EAP_CLIENT_ERROR の requested が permanent_id" logged "$t" EAP_CLIENT_ERROR '"requested":"permanent_id"'
	events "$t"

	step "R4-2: 同じ B が、仮名で始める"
	t=$(now)
	res=$(auth $B_IMSI r4-b-pseudonym recover_no_permanent_pseudonym)
	check R4 "B は拒否される（$res）" eq "$res" "exit 0 failures=0 auth_type=-"
	check R4 "ログ: PSEUDONYM_UNREADABLE の reason が unknown_key" logged "$t" PSEUDONYM_UNREADABLE '"reason":"unknown_key"'
	check R4 "ログ: EAP_CLIENT_ERROR の requested が permanent_id" logged "$t" EAP_CLIENT_ERROR '"requested":"permanent_id"'
	echo "    EAP_IDENTITY_INVALID の数: $(lab rc logs --no-color --since "$t" auth 2> /dev/null | grep -c EAP_IDENTITY_INVALID)"
	events "$t"

	step "R4-3: 永続 ID を返す端末の役 A が、再認証 ID で始める"
	t=$(now)
	res=$(auth $A_IMSI r4-a-reauth recover_reauth_lost_key)
	check R4 "A は、仮名か永続 ID、次に永続 ID を求められ、永続 ID のフル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R4 "ログ: REAUTH_FALLBACK の reason が unreadable" logged "$t" REAUTH_FALLBACK '"reason":"unreadable"'
	check R4 "ログ: PSEUDONYM_UNREADABLE の reason が unknown_key" logged "$t" PSEUDONYM_UNREADABLE '"reason":"unknown_key"'
	check R4 "ログ: 新しい鍵（印 $newind）で次の仮名を渡した" logged "$t" PSEUDONYM_ISSUED "\"key_indicator\":$newind"
	events "$t"
	res=$(auth $A_IMSI r4-a-next reauth_2_use)
	check R4 "A のその次は高速再認証で通る（新しい鍵で包んだ文脈。$res）" eq "$res" "exit 0 failures=0 auth_type=reauth"

	step "R4-4: 前の鍵の行を写しから戻す（新しい鍵を最後の行に残す）と、B は持っていた仮名で通る"
	{
		cat "$B/r4-keys-old"
		cat "$KEYS"
	} > "$WORK/keys.new" && cat "$WORK/keys.new" > "$KEYS" && rm -f "$WORK/keys.new"
	t=$(now)
	hup
	check R4 "鍵のファイルを 2 行（発行は印 $newind）にして読み直させた" logged "$t" PSEUDONYM_KEYS_RELOADED "\"count\":2,\"issuing_indicator\":$newind"
	res=$(auth $B_IMSI r4-b-back recover_no_permanent_key_back)
	check R4 "B が前の鍵の仮名で始めると、フル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
	check R4 "ログ: PSEUDONYM_ACCEPTED の key_indicator が前の鍵の印 $oldind" logged "$t" PSEUDONYM_ACCEPTED "\"key_indicator\":$oldind"
	events "$t"
}

r5() {
	step "R5: 発行の設定が both のまま、鍵のファイルがない"
	(umask 077 && cp "$KEYS" "$B/r5-keys")
	rm -f "$KEYS"
	t=$(now)
	lab rc up -d --no-build --force-recreate --wait --wait-timeout 40 auth acct > /dev/null 2>&1
	rc=$?
	check R5 "auth は起動しない（compose の --wait が失敗で終わる。終了コード $rc）" ne "$rc" 0
	cid=$(lab rc ps -aq auth)
	echo "    auth のコンテナ: $(docker inspect -f 'status={{.State.Status}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' "$cid")（restart: always なので、終了と起動を繰り返す）"
	lab rc up -d --no-build --wait --wait-timeout 60 acct > /dev/null 2>&1
	check R5 "acct は鍵のファイルがなくても起動する（$(docker inspect -f 'status={{.State.Status}} health={{.State.Health.Status}}' "$(lab rc ps -aq acct)")）" eq "$?" 0
	lab rc logs --no-color --since "$t" auth 2> /dev/null | python3 -I -c '
import json, sys
seen = {}
for line in sys.stdin:
    i = line.find("{")
    if i < 0:
        continue
    try:
        d = json.loads(line[i:])
    except ValueError:
        continue
    k = (d.get("level"), d.get("event_id"), d.get("msg"), d.get("required"), d.get("error"))
    seen[k] = seen.get(k, 0) + 1
for (lv, e, m, req, err), n in seen.items():
    print(f"    auth: {lv} {e} 「{m}」" + (f" required={req} error={err}" if err else "") + f" ×{n}")
'
	lab rc logs --no-color --since "$t" acct 2> /dev/null | grep -o '"event_id":"PSEUDONYM_KEYS_[A-Z]*"' | sort | uniq -c | sed 's/^ */    acct: /'
	res=$(auth $A_IMSI r5-down full_aka)
	check R5 "auth が動いていない間、端末の認証は応答がなく失敗する（$res）" ne "${res%% failures*}" "exit 0"

	cp "$B/r5-keys" "$KEYS"
	chmod 644 "$KEYS"
	t=$(now)
	lab rc up -d --no-build --force-recreate --wait --wait-timeout 120 auth acct > /dev/null 2>&1
	check R5 "鍵のファイルを戻すと auth が起動する" eq "$?" 0
	check R5 "ログ: auth が鍵を読んだ（PSEUDONYM_KEYS_LOADED）" logged "$t" PSEUDONYM_KEYS_LOADED
	res=$(auth $A_IMSI r5-after reauth_1_issue)
	check R5 "A が永続 ID のフル認証で通る（$res）" eq "$res" "exit 0 failures=0 auth_type=full"
}

case ${1:?段（all・prep・r1〜r5）} in
all)
	prep
	r1
	r2
	r3
	r4
	r5
	;;
prep | r1 | r2 | r3 | r4 | r5) "$1" ;;
*)
	echo "段は all・prep・r1・r2・r3・r4・r5" >&2
	exit 2
	;;
esac
echo "== FAIL の数: $fails"
[ "$fails" -eq 0 ]
