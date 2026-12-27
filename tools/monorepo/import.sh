#!/usr/bin/env bash
# 7 つのリポジトリ（aka-mvpset と 6 つのノード）を、1 つのリポジトリ（モノリポ）に、中身を変えずに履歴つきで取り込む（tools/monorepo/README.md）。
#   tools/monorepo/import.sh <aka-mvpset の ref> <取り込み先のディレクトリ>
#     <aka-mvpset の ref>: タグ（例 mvpset-v1.5.0）かブランチ（main）かコミット。6 つのノードは、その aka-mvpset の versions.env のコミットで取り込む
#     <取り込み先>: まだコミットのない git のリポジトリ（なければ作る）なら最初の取り込み、取り込み済みなら取り込み直し（次の版へ進める）
#   MONOREPO_SRC_BASE: 取り出し元（既定 https://github.com/oyaguma3 。手元の写しで試すときは、7 つを置いたディレクトリ）
# 取り込み方: リポジトリごとに 1 つのマージコミットを作る。親は「取り込み先の先頭」と「もとのコミット」なので、もとのコミットは
# ハッシュのまま取り込み先に入る（git show <もとのコミット> が使え、versions.env のコミットから束を作る deploy/bin/build-images が変更なしで動く）。
# ディレクトリの中身は、もとのコミットの中身にちょうど置き換える（手で混ぜない）。取り込んだコミットは IMPORT.txt に書く。
# push はしない（確かめてから、動かした人が行う）。
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REF=${1:?aka-mvpset の ref（タグ・ブランチ・コミット）}
DEST=${2:?取り込み先のディレクトリ}
BASE=${MONOREPO_SRC_BASE:-https://github.com/oyaguma3}
MAIN=aka-mvpset
NODES=(aka-vecgen aka-radius aka-provisioner aka-ossbss radsec-edge radsec-ca)
# versions.env の変数の名前（NODES と同じ順）
VARS=(VECGEN_REF RADIUS_REF PROVISIONER_REF OSSBSS_REF EDGE_REF CA_REF)

say() { echo "== $*"; }
die() { echo "import: $*" >&2; exit 1; }
g() { git -C "$DEST" "$@"; }

mkdir -p "$DEST"
[ -d "$DEST/.git" ] || git -C "$DEST" init -q -b main
[ -z "$(g status --porcelain)" ] || die "$DEST に、コミットしていない変更がある"
{ g config user.name > /dev/null && g config user.email > /dev/null; } || die "git の user.name と user.email を設定する（取り込みのコミットに使う）"

first=0
if ! g rev-parse -q --verify HEAD > /dev/null; then
	first=1
	say "最初の取り込み: ルートのファイルを置く"
	cp -R "$HERE/root/." "$DEST/"
	g add -A
	g commit -q -m "モノリポのルート（README と、イメージの束を作るワークフロー）"
else
	[ -f "$DEST/IMPORT.txt" ] || die "$DEST は、この台本で取り込んだリポジトリではない（IMPORT.txt がない）"
fi

# もとのリポジトリのブランチとタグを取る。タグは <リポジトリ>/<タグ> の名前で残す（7 つに同じ名前のタグがあるため）。
# ブランチは取り込みの間だけ refs/import/ に置き、最後に消す（取り込むコミットから辿れない履歴は残らない）
fetch() { # <リポジトリ>
	g fetch -q --no-tags "$BASE/$1" "+refs/heads/*:refs/import/$1/heads/*" "+refs/tags/*:refs/tags/$1/*"
}
# ref をコミットに解く（タグ → ブランチ → コミットの順）
resolve() { # <リポジトリ> <ref>
	g rev-parse -q --verify "refs/tags/$1/$2^{commit}" 2> /dev/null ||
		g rev-parse -q --verify "refs/import/$1/heads/$2^{commit}" 2> /dev/null ||
		g rev-parse -q --verify "$2^{commit}" 2> /dev/null ||
		die "$1 に $2 がない"
}
# ディレクトリの中身を、もとのコミットの中身に置き換えて、マージコミットにする
graft() { # <リポジトリ> <コミット> <説明>
	local repo=$1 commit=$2 note=$3 cur
	cur=$(g rev-parse -q --verify "HEAD:$repo" 2> /dev/null || true)
	if [ "$cur" = "$(g rev-parse "$commit^{tree}")" ] && g merge-base --is-ancestor "$commit" HEAD; then
		say "$repo は ${commit:0:7} のまま（変わらない）"
		return
	fi
	local out
	out=$(g merge -s ours --no-commit --allow-unrelated-histories "$commit" 2>&1) || { echo "$out" >&2; die "$repo: マージを始められない"; }
	g rm -r -q --ignore-unmatch "$repo"
	rm -rf "${DEST:?}/$repo"
	g read-tree --prefix="$repo/" -u "$commit"
	g commit -q -m "$repo を ${commit:0:7} で取り込む（$note）"
	say "$repo を ${commit:0:7} で取り込んだ"
}

say "取り出し元 $BASE"
fetch "$MAIN"
main_commit=$(resolve "$MAIN" "$REF")
graft "$MAIN" "$main_commit" "$REF"

declare -A pinned
while IFS='=' read -r k v; do pinned[$k]=$v; done < <(grep -E '^[A-Z_]+_REF=[0-9a-f]{40}$' "$DEST/$MAIN/versions.env")
manifest="# tools/monorepo/import.sh が書く。取り込んだコミット（もとのリポジトリのハッシュのまま）と、その中身（tree）。$MAIN の ref: $REF"$'\n'
manifest+="$MAIN $main_commit $(g rev-parse "$main_commit^{tree}")"$'\n'
for i in "${!NODES[@]}"; do
	repo=${NODES[$i]}
	commit=${pinned[${VARS[$i]}]:-}
	[ -n "$commit" ] || die "versions.env に ${VARS[$i]} がない"
	fetch "$repo"
	g cat-file -e "$commit^{commit}" 2> /dev/null || die "$repo に $commit がない（versions.env の ${VARS[$i]}）"
	# ref がタグなら、ノードの同じ名前のタグが versions.env のコミットを指していることを確かめる（タグは versions.env のコミットに付ける決まり）
	if tagged=$(g rev-parse -q --verify "refs/tags/$repo/$REF^{commit}" 2> /dev/null); then
		[ "$tagged" = "$commit" ] || die "$repo のタグ $REF（${tagged:0:7}）が、versions.env の ${VARS[$i]}（${commit:0:7}）と違う"
	fi
	graft "$repo" "$commit" "$MAIN $REF の versions.env"
	manifest+="$repo $commit $(g rev-parse "$commit^{tree}")"$'\n'
done

printf '%s' "$manifest" > "$DEST/IMPORT.txt"
if [ -n "$(g status --porcelain IMPORT.txt)" ]; then
	g add IMPORT.txt
	g commit -q -m "取り込んだコミットの一覧（$MAIN $REF）"
fi
# 取り込みの間だけ置いたブランチの ref を消す
g for-each-ref --format='%(refname)' refs/import/ | while read -r r; do g update-ref -d "$r"; done

say "照らし合わせ"
"$HERE/verify.sh" "$DEST"
if [ "$first" = 1 ]; then
	echo
	echo "最初の取り込みが済んだ。この後（tools/monorepo/README.md）:"
	echo "  1. もとのタグと照らす:  tools/monorepo/verify.sh $DEST --tag <タグ>"
	echo "  2. 取り込み先のリポジトリへ push する（ブランチ main と、タグ。タグは <リポジトリ>/<タグ> の名前）"
	echo "  3. ワークフロー build-images を手で動かし、束を取って sha256sum -c で確かめる"
fi
