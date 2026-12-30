#!/bin/bash
# Chargeable-User-Identity（CUI。RFC 4372）の手元の通し。lab.sh の検証環境（本物の Valkey・aka-vecgen・エッジの代わりの radsecproxy）で、
# 返す条件、回転の値と範囲、固定の値、Accounting の IMSI の決め方、管理API の逆引き、高速再認証、鍵がないときの動きを確かめる。
#
#   export WORK=<作業場所>（lab.sh と同じ。$WORK/bin/eapaka_test を置いておく）
#   RADIUS_SRC=<aka-radius の作業ツリー> RADIUS_IMAGE_TAG=<イメージのタグ> verify/reauth/cui.sh
#
# 検証環境を立てるところから行い、結果を 1 行ずつ（PASS・FAIL）書く。終わっても片付けない（lab.sh down で片付ける）。
# エッジの代わり: a は CUI を求めない AP、c は CUI を求める AP、d は CUI を求めて Operator-Name も付ける AP（どれもテナント 42）。
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
L=$T/lab.sh
WORK=${WORK:?作業場所}
export ONE_TENANT=1
IMSI=${IMSI:-440109999200001}
REALM=wlan.mnc010.mcc440.3gppnetwork.org
AP_SECRET=ap-secret-0123456789
pass=0 fail=0
check() { # <番号> <説明> <条件の結果（0 なら合格）>
	if [ "$3" -eq 0 ]; then pass=$((pass + 1)) && echo "PASS $1 $2"; else fail=$((fail + 1)) && echo "FAIL $1 $2"; fi
}
ok() { [ "$1" = "$2" ]; }
# auth <名前> <ポート> <ケース...>: 認証を流し、全部のケースが通れば 1 を返す（eapaka_test の終了コードが 0）
auth() { "$L" run "$@" | grep -c '^exit 0'; }
# last <項目>: auth のログの最後の成功（AUTH_SUCCESS・REAUTH_SUCCESS）の行の項目
last() { "$L" authlog 'AUTH_SUCCESS|REAUTH_SUCCESS' | tail -1 | python3 -I -c 'import json,sys; print(json.loads(sys.stdin.read() or "{}").get(sys.argv[1],""))' "$1"; }
# jget <式>: 標準入力の JSON から値を取り出す
jget() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1" 2> /dev/null; }
# accept89 <名前>: eapaka_test が受け取った Access-Accept の属性に Chargeable-User-Identity（89）があれば、その長さ
accept89() { grep -h '^radius_attrs=' "$WORK/run/$1/trace.log" "$WORK/run/$1/stdout.log" 2> /dev/null | tail -1 | grep -o '89(len=[0-9]*)' | head -1; }
# acct <種類> <Acct-Session-Id> [CUI] [Operator-Name]: エッジ a に Accounting を送る（User-Name は匿名、Class なし）
# ACCT_PORT で送り先のエッジの代わりを変える（15813 はテナント 7 の t7）
acct() { ACCT_CUI=${3:-} ACCT_OPERATOR_NAME=${4:-} python3 -I "$T/acct.py" "127.0.0.1:${ACCT_PORT:-13813}" "$AP_SECRET" "$1" "anonymous@$REALM" "$2" "" 60 1000 2000 > /dev/null; }
# acctline <Acct-Session-Id> <event_id>: acct のログの該当の行の数
acctline() { "$L" rc logs --no-color acct 2> /dev/null | grep "\"acct_session_id\":\"$1\"" | grep -c "\"event_id\":\"$2\""; }
acctimsi() { "$L" rc logs --no-color acct 2> /dev/null | grep "\"acct_session_id\":\"$1\"" | grep '"event_id":"ACCT_START"' | tail -1 | python3 -I -c 'import json,sys; print(json.loads(sys.stdin.read().split("|",1)[-1] or "{}").get("imsi",""))'; }
patch() { "$L" rapi PATCH "/subscribers/$IMSI" "$1" > /dev/null; }

echo "== 立てる"
"$L" up > "$WORK/cui-up.log" 2>&1 || { tail -20 "$WORK/cui-up.log"; exit 1; }
"$L" sub

echo "== 返す条件（既定は requested）と回転の値"
n=$(auth cui-a 13812 "$T/cases/cui_full.yaml")
check C01 "CUI を求めない AP には返さない（Accept は返す）" $([ "$n" = 1 ] && ok "$(last cui_kind)" none && [ -z "$(accept89 cui-a)" ]; echo $?)
n=$(auth cui-c1 16812 "$T/cases/cui_full.yaml")
V1=$(last cui)
check C02 "CUI を求める AP に回転の値（~ で始まる 23 文字）を返す" $([ "$n" = 1 ] && ok "$(last cui_kind)" rotate && [ ${#V1} = 23 ] && [ "${V1:0:1}" = "~" ]; echo $?)
check C03 "Access-Accept の CUI がエッジの代わりを通って AP の役に届く（属性 89、長さ 23）" $(ok "$(accept89 cui-c1)" '89(len=23)'; echo $?)
cur=$("$L" rapi GET "/subscribers/$IMSI" | jget 'd["cui"]["mode"]+" "+d["cui"].get("current","")')
check C04 "管理API の加入者の今の回転の値が、返した値と同じ" $(ok "$cur" "rotate $V1"; echo $?)
auth cui-c2 16812 "$T/cases/cui_full.yaml" > /dev/null
check C05 "同じ期間のもう一度の認証は同じ値" $(ok "$(last cui)" "$V1"; echo $?)
auth cui-d1 17812 "$T/cases/cui_full.yaml" > /dev/null
V2=$(last cui)
check C06 "Operator-Name の付いた要求には別の値（ログに operator_name）" $([ -n "$V2" ] && [ "$V2" != "$V1" ] && ok "$(last operator_name)" 1example.net; echo $?)

echo "== 逆引きとセッション"
out=$("$L" rapi GET "/cui/lookup?cui=$V1")
check C07 "回転の値から加入者・期間・範囲（テナント 42）を引ける" $(ok "$(echo "$out" | jget 'd["kind"]+" "+d["items"][0]["imsi"]+" "+str(d["items"][0]["scopeMatched"])+" "+str(d["items"][0]["tenantId"])')" "rotate $IMSI True 42"; echo $?)
m1=$("$L" rapi GET "/cui/lookup?cui=$V2" | jget 'd["items"][0]["imsi"]+" "+str(d["items"][0]["scopeMatched"])')
m2=$("$L" rapi GET "/cui/lookup?cui=$V2&operatorName=1example.net" | jget 'd["items"][0]["imsi"]+" "+str(d["items"][0]["scopeMatched"])')
check C08 "Operator-Name つきの値は、Operator-Name を指定したときだけ範囲が合う" $(ok "$m1" "$IMSI False" && ok "$m2" "$IMSI True"; echo $?)
sess=$("$L" rapi GET "/sessions?imsi=$IMSI" | jget 'sorted(set((s.get("cui","-"),s.get("operatorName","-")) for s in d["items"]))')
check C09 "セッションに返した CUI と Operator-Name が残る" $(echo "$sess" | grep -q "('$V1', '-')" && echo "$sess" | grep -q "('$V2', '1example.net')" && echo "$sess" | grep -q "('-', '-')"; echo $?)
dec=$("$L" rc exec -T admin aka-radius cui decode -cui "$V1" -operator cui-lab -reason "手元の通し" 2>&1)
check C10 "ノードのコマンド cui decode で戻せて、監査ログに残る" $(echo "$dec" | grep -q "imsi: $IMSI" && echo "$dec" | grep -q 'scope: tenant 42' && "$L" rapi GET '/audit-logs?limit=5' | grep -q '"action":"cui.decode"'; echo $?)

echo "== Accounting（User-Name は匿名、Class なし。CUI はエッジの代わりをそのまま通る）"
acct start cui-acct-1 "$V1"
check C11 "回転の CUI から IMSI を決める" $(ok "$(acctimsi cui-acct-1)" "$IMSI"; echo $?)
acct start cui-acct-2 "$V2"
check C12 "Operator-Name の合わない CUI は使わない（WARN。IMSI は決まらない）" $([ "$(acctline cui-acct-2 ACCT_CUI_SCOPE_MISMATCH)" = 1 ] && [ "$(acctline cui-acct-2 ACCT_IMSI_UNKNOWN)" = 1 ]; echo $?)
acct start cui-acct-3 "$V2" 1example.net
check C13 "Operator-Name の合う CUI から IMSI を決める" $(ok "$(acctimsi cui-acct-3)" "$IMSI"; echo $?)

echo "== 固定の値"
patch '{"cui":{"mode":"fixed","value":"alice@example.com"}}'
auth cui-c3 16812 "$T/cases/cui_full.yaml" > /dev/null
f1="$(last cui_kind) $(last cui) $(accept89 cui-c3)"
auth cui-d2 17812 "$T/cases/cui_full.yaml" > /dev/null
check C14 "固定にした加入者には決めた値を返す（Operator-Name が付いていても同じ値）" $(ok "$f1" "fixed alice@example.com 89(len=17)" && ok "$(last cui)" alice@example.com; echo $?)
check C15 "固定の値から加入者を引ける" $(ok "$("$L" rapi GET '/cui/lookup?cui=alice%40example.com' | jget 'd["kind"]+" "+str(d["total"])+" "+d["items"][0]["imsi"]')" "fixed 1 $IMSI"; echo $?)
acct start cui-acct-4 alice@example.com
check C16 "固定の CUI から Accounting の IMSI を決める" $(ok "$(acctimsi cui-acct-4)" "$IMSI"; echo $?)
ACCT_PORT=15813 acct start cui-acct-5 alice@example.com
check C16b "ほかのテナントのエッジから届いた固定の CUI は使わない（IMSI は決まらない）" $([ -z "$(acctimsi cui-acct-5)" ] && [ "$(acctline cui-acct-5 ACCT_IMSI_UNKNOWN)" = 1 ]; echo $?)
ACCT_PORT=15813 acct start cui-acct-6 "$V1"
check C16c "ほかのテナントのエッジから届いた回転の CUI も使わない（WARN）" $([ -z "$(acctimsi cui-acct-6)" ] && [ "$(acctline cui-acct-6 ACCT_CUI_SCOPE_MISMATCH)" = 1 ]; echo $?)
auth cui-a2 13812 "$T/cases/cui_full.yaml" > /dev/null
check C17 "固定でも、求めない AP には返さない" $(ok "$(last cui_kind)" none; echo $?)

echo "== 高速再認証"
patch '{"cui":{"mode":"rotate"}}'
"$L" issue both > /dev/null
n=$(auth cui-r1 16812 "$T/cases/reauth_1_issue.yaml" "$T/cases/reauth_2_use.yaml")
check C18 "高速再認証の Access-Accept にも同じ回転の値を返す" $([ "$n" = 1 ] && "$L" authlog REAUTH_SUCCESS | tail -1 | grep -q "\"cui\":\"$V1\""; echo $?)
patch '{"cui":{"mode":"fixed","value":"device-01"}}'
n=$(auth cui-r2 16812 "$T/cases/reauth_2_use.yaml")
check C19 "CUI の設定だけを変えても高速再認証は続き、次の高速再認証から新しい設定の値を返す" $([ "$n" = 1 ] && "$L" authlog REAUTH_SUCCESS | tail -1 | grep -q '"cui":"device-01"' && [ "$("$L" authlog REAUTH_FALLBACK | wc -l)" = 0 ]; echo $?)

echo "== 鍵がないとき"
mv "$WORK/radius/deployments/cui/keys" "$WORK/cui-keys.saved"
"$L" recreate > /dev/null
check C20 "鍵がなくても起動し、WARN（CUI_KEYS_NONE）を出す" $("$L" authlog CUI_KEYS_NONE | grep -q '"level":"WARN"'; echo $?)
auth cui-n1 16812 "$T/cases/cui_full.yaml" > /dev/null
check C21 "鍵がなくても固定の値は返す" $(ok "$(last cui)" device-01; echo $?)
patch '{"cui":{"mode":"rotate"}}'
n=$(auth cui-n2 16812 "$T/cases/cui_full.yaml")
check C22 "鍵がなければ回転の値は返さない（Accept は返す）" $([ "$n" = 1 ] && ok "$(last cui_kind)" none; echo $?)
check C23 "鍵がなければ管理API は今の値を出さず、逆引きは keysLoaded が false" $(ok "$("$L" rapi GET "/subscribers/$IMSI" | jget 'd["cui"].get("current","-")')" - && ok "$("$L" rapi GET "/cui/lookup?cui=$V1" | jget 'str(d["keysLoaded"])+" "+str(len(d["items"]))')" "False 0"; echo $?)
cp "$WORK/cui-keys.saved" "$WORK/radius/deployments/cui/keys"
"$L" rc kill -s HUP auth acct admin > /dev/null 2>&1
sleep 1
auth cui-n3 16812 "$T/cases/cui_full.yaml" > /dev/null
check C24 "鍵を戻して SIGHUP で読み直すと、前と同じ回転の値に戻る" $("$L" authlog CUI_KEYS_RELOADED | grep -q . && ok "$(last cui)" "$V1"; echo $?)

echo "== 返す条件の切り替え"
"$L" setenv RADIUS_CUI off
auth cui-o1 16812 "$T/cases/cui_full.yaml" > /dev/null
check C25 "RADIUS_CUI=off では、求められても返さない" $(ok "$(last cui_kind)" none && [ -z "$(accept89 cui-o1)" ]; echo $?)
"$L" setenv RADIUS_CUI always
auth cui-o2 13812 "$T/cases/cui_full.yaml" > /dev/null
check C26 "RADIUS_CUI=always では、求められていなくても返す" $(ok "$(last cui)" "$V1" && ok "$(accept89 cui-o2)" '89(len=23)'; echo $?)
"$L" setenv RADIUS_CUI ""

echo "== ログ"
warn=$("$L" rc logs --no-color auth acct admin 2> /dev/null | grep -E '"level":"(WARN|ERROR)"' | grep -vcE 'CUI_KEYS_NONE|ACCT_CUI_SCOPE_MISMATCH|ACCT_IMSI_UNKNOWN|ACCT_SESSION_NOT_FOUND|ACCT_TENANT_UNKNOWN')
check C27 "見込みのもの以外の WARN・ERROR がない（$warn 行）" $([ "$warn" = 0 ]; echo $?)
echo "== 結果: PASS $pass、FAIL $fail"
[ "$fail" = 0 ]
