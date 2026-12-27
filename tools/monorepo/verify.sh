#!/usr/bin/env bash
# モノリポの中身が、取り込んだもとのコミットと同じであることを確かめる（tools/monorepo/README.md）。
#   tools/monorepo/verify.sh <モノリポのディレクトリ> [--tag <タグ>] [--bundle <束の SHA256SUMS>]
# いつも確かめること（IMPORT.txt の行ごと）:
#   - もとのコミットがリポジトリの中にあり、今の先頭から辿れる（履歴つきで入っている）
#   - ディレクトリの中身（tree）が、もとのコミットの中身と同じ（1 バイトでも違えばハッシュが変わる）
#   - 6 つのノードのコミットが、aka-mvpset/versions.env のコミットと同じ（束はこのコミットから作る）
# --tag: もとの公開のリポジトリ（MONOREPO_SRC_BASE。既定 https://github.com/oyaguma3）のそのタグが、同じコミットを指していることも確かめる。
#        コミットのハッシュは中身と履歴から決まるので、同じハッシュなら、もとのリポジトリと同じものが入っている
# --bundle: 別の所で作った束の SHA256SUMS の src/<リポジトリ>.tar が、ここから作る git archive と同じことも確かめる
#        （イメージの ID は作るたびに変わるので比べない。ソースの tar は同じコミットなら同じになる）
set -euo pipefail

DEST=${1:?モノリポのディレクトリ}
shift
TAG='' BUNDLE=''
while [ $# -gt 0 ]; do
	case $1 in
	--tag) TAG=${2:?タグ}; shift 2 ;;
	--bundle) BUNDLE=${2:?SHA256SUMS のファイル}; shift 2 ;;
	*) echo "verify: 知らない引数 $1" >&2; exit 2 ;;
	esac
done
BASE=${MONOREPO_SRC_BASE:-https://github.com/oyaguma3}
MAIN=aka-mvpset
declare -A VAR=([aka-vecgen]=VECGEN_REF [aka-radius]=RADIUS_REF [aka-provisioner]=PROVISIONER_REF [aka-ossbss]=OSSBSS_REF [radsec-edge]=EDGE_REF [radsec-ca]=CA_REF)

g() { git -C "$DEST" "$@"; }
ng=0
bad() { echo "NG  $*"; ng=$((ng + 1)); }
ok() { echo "OK  $*"; }

[ -f "$DEST/IMPORT.txt" ] || { echo "verify: $DEST/IMPORT.txt がない" >&2; exit 2; }
[ -z "$(g status --porcelain)" ] || bad "コミットしていない変更がある"
declare -A pinned
while IFS='=' read -r k v; do pinned[$k]=$v; done < <(grep -E '^[A-Z_]+_REF=[0-9a-f]{40}$' "$DEST/$MAIN/versions.env")

n=0
while read -r repo commit tree; do
	case $repo in '' | '#'*) continue ;; esac
	n=$((n + 1))
	if ! g cat-file -e "$commit^{commit}" 2> /dev/null; then bad "$repo: もとのコミット $commit がない"; continue; fi
	g merge-base --is-ancestor "$commit" HEAD || bad "$repo: もとのコミット ${commit:0:7} が、先頭から辿れない"
	want=$(g rev-parse "$commit^{tree}")
	have=$(g rev-parse -q --verify "HEAD:$repo" 2> /dev/null || echo なし)
	[ "$want" = "$tree" ] || bad "$repo: IMPORT.txt の tree が、もとのコミットの中身と違う"
	if [ "$have" = "$want" ]; then ok "$repo: 中身が ${commit:0:7} と同じ（tree ${want:0:12}）"; else bad "$repo: 中身が ${commit:0:7} と違う（今 ${have:0:12}、もと ${want:0:12}）"; fi
	if [ "$repo" != "$MAIN" ]; then
		p=${pinned[${VAR[$repo]:-none}]:-}
		[ "$p" = "$commit" ] || bad "$repo: versions.env の ${VAR[$repo]:-?}（${p:0:7}）と、取り込んだコミット（${commit:0:7}）が違う"
	fi
	if [ -n "$TAG" ]; then
		# 注釈つきタグは <タグ>^{} の行がコミットを指す
		remote=$(git ls-remote "$BASE/$repo" "refs/tags/$TAG" "refs/tags/$TAG^{}" | sort -k2 | tail -n 1 | cut -f1)
		if [ "$remote" = "$commit" ]; then ok "$repo: もとのタグ $TAG と同じコミット"; else bad "$repo: もとのタグ $TAG は ${remote:-なし}、取り込んだのは $commit"; fi
	fi
	if [ -n "$BUNDLE" ] && [ "$repo" != "$MAIN" ]; then
		sum=$(g archive --format=tar "$commit" | sha256sum | cut -d' ' -f1)
		theirs=$(awk -v f="src/$repo.tar" '$2 == f || $2 == "*" f {print $1}' "$BUNDLE")
		if [ "$sum" = "$theirs" ]; then ok "$repo: ソースの tar が、束の SHA256SUMS と同じ"; else bad "$repo: ソースの tar が、束の SHA256SUMS と違う（ここ ${sum:0:12}、束 ${theirs:0:12}）"; fi
	fi
done < "$DEST/IMPORT.txt"
[ "$n" = 7 ] || bad "IMPORT.txt の行が 7 つでない（$n）"

if [ "$ng" = 0 ]; then
	echo "照らし合わせ: すべて同じ（$n リポジトリ）"
else
	echo "照らし合わせ: 違いが $ng 件" >&2
	exit 1
fi
