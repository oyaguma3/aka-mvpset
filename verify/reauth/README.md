# 仮名認証と高速再認証の手元の通し（verify/reauth）

aka-radius の仮名認証と高速再認証（aka-radius の設計概要 §8.5・§8.6）を、手元の Docker で確かめる道具と結果。
試験の道具 [eapaka_test](https://github.com/oyaguma3/eapaka_test) を端末と AP の役にして、エッジの代わりの radsecproxy を通して aka-radius に認証を流す。

実機（AP と端末）の確かめは、別の EAP サーバーを相手にした基準取りが [hostapd/](hostapd/README.md)、VPS の aka-radius を相手にしたものが [vps/](vps/README.md)。

## 作り

```
eapaka_test ──UDP──▶ エッジの代わり a（テナント 42）─┐   （CUI の確かめでは c・d も。下の「Chargeable-User-Identity」）
（AP と端末の役）      エッジの代わり b（テナント 42）─┼─UDP─▶ aka-radius（auth・acct）──mTLS──▶ aka-vecgen
acct.py ────UDP──▶ エッジの代わり t7（テナント 7） ─┘
```

- エッジの代わりは、本物のエッジと同じイメージの radsecproxy。UDP で受けてテナントの刻印（Vendor-Specific 32473/1）を付け、UDP で auth・acct へ送る。
  本物のエッジは RadSec（TLS）で受けるが、刻印の付け方と、EAP の中身と User-Name を素通しにする点は同じ。
- a と b は同じテナントの別のエッジ（フル認証と高速再認証が別のエッジを通る場面）、t7 は別のテナントのエッジ（刻印のテナントが変わる場面）。
  ホストからは 127.0.0.1 の 13812・14812・15812（認証）と 13813・14813・15813（Accounting）。
- 加入者は試験用の 1 件（IMSI 440109999200001。鍵は eapaka_test の試験の値）。ルールはテナント 42 と 7。
  `IMSI=<15 桁>` を渡すと、`sub`・`run` はその加入者を使う（鍵は同じ試験の値。規模と復旧の台本が、加入者を増やすのに使う）。

## ファイル

| ファイル | 内容 |
|---|---|
| `lab.sh` | 検証環境を立てる・動かす・片付ける（下の「段」） |
| `scale.sh` | 規模: 高速再認証の文脈 1 件の大きさと、20 万件あるときのメモリー・ファイル・時間を測る（下の「規模と復旧」） |
| `recover.sh` | 復旧: Valkey を戻す・データ面を作り直す・鍵を失う場面を、端末の役で確かめる（下の「規模と復旧」） |
| `cui.sh` | Chargeable-User-Identity（CUI）: 返す条件、回転の値と範囲、固定の値、Accounting、逆引き、高速再認証、鍵がないときの動きを通す（下の「Chargeable-User-Identity」） |
| `compose.radius.yaml`、`compose.vecgen.yaml` | aka-radius・aka-vecgen の compose に重ねる設定（エッジの代わり 5 つ、アドレス） |
| `acct.py` | AP の役として Accounting-Request を 1 つ送る（User-Name に仮名や再認証 ID を入れる。環境変数で CUI と Operator-Name も付けられる。標準ライブラリだけ） |
| `cases/` | eapaka_test のケース（この検証環境の加入者で動く形。期待は aka-radius の動き） |
| `results/` | 結果（`baseline.txt` 実装の前、`pseudonym.txt` 仮名、`reauth.txt` 高速再認証、`accounting.txt` Accounting と管理API、`scale.txt` 規模、`recovery.txt` 復旧、`cui.txt` CUI） |

## 使い方

用意するもの: Docker、Go（eapaka_test のビルド）、`~/projects/` の下の aka-vecgen・aka-radius・eapaka_test、
イメージ `aka-vecgen-aka-vecgen:latest`・`aka-radius:<タグ>`・`radsec-edge/radsecproxy:1.11.5-pc2`。

```sh
export WORK=<消してよい新しいディレクトリ>
mkdir -p $WORK/bin
(cd ~/projects/eapaka_test && CGO_ENABLED=0 go build -o $WORK/bin/eapaka_test ./cmd/eapaka_test)

# aka-radius の作業ツリーを試すとき（省くと versions.env の版）
(cd ~/projects/aka-radius && docker build --build-arg VERSION=lab -t aka-radius:lab .)
export RADIUS_SRC=~/projects/aka-radius RADIUS_IMAGE_TAG=lab RADIUS_ENV_EXTRA='RADIUS_IDENTITY_ISSUE=both'

verify/reauth/lab.sh up          # 立てる（仮名の鍵のファイルも作る）
verify/reauth/lab.sh sub         # 加入者を両側に登録する
verify/reauth/lab.sh run r1 13812 verify/reauth/cases/reauth_1_issue.yaml verify/reauth/cases/reauth_2_use.yaml
verify/reauth/lab.sh down        # 片付ける
verify/reauth/lab.sh probe-check # 立てて、外形監視と同じ認証（永続 ID のフル認証。EAP-AKA と EAP-AKA'）が規則の違反なしで通ることを確かめる
```

段:

| 段 | 内容 |
|---|---|
| `up`・`down` | 立てる・片付ける。compose のプロジェクト名は `reauthvecgen`・`reauthradius`（ほかの検証環境のボリュームに触れない） |
| `sub` | 加入者を aka-vecgen と aka-radius に登録する（`IMSI=<15 桁>` で別の加入者） |
| `probe-check` | `up`・`sub` の後に、外形監視（`deploy/probe`）と同じ形の認証を eapaka_test の規則の既定のまま流し、通らなければ失敗で終わる。束を作る CI（`build-images.yml`）が、束の aka-vecgen・aka-radius・eapaka_test の組み合わせを確かめるのに使う（`AKA_SRC` に 3 つのリポジトリを置いたディレクトリを渡す）。v1.2.0 までの aka-radius のイメージ（`RADIUS_IMAGE_TAG`）で流すと、EAP-Success の Identifier の規則（R-04）で落ちる |
| `run <名前> [ポート] [ケース...]` | eapaka_test でケースを流す。結果は `$WORK/run/<名前>/`（`report.xml`、`trace.log`）。`CONFORMANCE_RULES='{ R-04: warn }'` で規則の扱いを上書きできる |
| `issue <none\|pseudonym\|reauth\|both>` | 端末に渡す次の ID の設定を変えて auth を作り直す |
| `recreate` | auth・acct・admin を今のイメージで作り直す（Valkey と加入者は残る） |
| `key <印>`・`hup` | 仮名の鍵のファイルに新しい鍵を足す・auth に `SIGHUP` を送る |
| `rapi <メソッド> <パス> [本文]` | aka-radius の管理API を呼ぶ |
| `valkey <コマンド...>` | aka-radius の Valkey にコマンドを送る |
| `authlog <event_id の正規表現>`・`logs` | auth のログの該当の行・`event_id` ごとの数 |
| `backup <radius\|vecgen> <ファイル>`・`restore <radius\|vecgen> <ファイル>` | ノードの `scripts/backup-valkey.sh`・`restore-valkey.sh` で、Valkey の写しを取る・戻して起動し直す。ノードの台本は素の `docker compose` を呼ぶので、この検証環境のプロジェクトと重ね合わせを `COMPOSE_PROJECT_NAME`・`COMPOSE_FILE` で渡している |
| `rc <引数...>`・`vc <引数...>` | aka-radius・aka-vecgen の compose（この検証環境のプロジェクト）をそのまま呼ぶ |

- ケースは保存した ID（`$WORK/run/ids.json`）を続けて使うので、順に流す（例: `reauth_1_issue` → `reauth_2_use` → `reauth_3_chain`）。
- 1 つのケースだけを流したときは PASS・FAIL の行が出ない。終了コードと `report.xml` の `failures` を見る。
- 端末の役が持つ SQN と ID（`$WORK/run/sqn.json`・`ids.json`）は IMSI ごとに分かれて入る。検証環境を立て直したら `$WORK/run` を消す（端末の役の SQN だけが進んだままだと、最初の認証で再同期が起きる）。
- 手元に sudo がない前提で、コンテナ（UID 65532）が読むファイルを試しの間だけ 644・777 にしている。

## 規模と復旧（scale.sh・recover.sh）

どちらも、発行を `both` にして `lab.sh up` で立てたばかりの検証環境で動かす（`RADIUS_ENV_EXTRA='RADIUS_IDENTITY_ISSUE=both'`）。
終わったら `lab.sh down`。立て直すときは `$WORK/run`・`$WORK/backup`・`$WORK/scale` も消す。

```sh
export WORK=<消してよい新しいディレクトリ> RADIUS_ENV_EXTRA='RADIUS_IDENTITY_ISSUE=both'
verify/reauth/lab.sh up && verify/reauth/recover.sh all && verify/reauth/lab.sh down   # 復旧（約 4 分）
rm -rf $WORK/run $WORK/backup
verify/reauth/lab.sh up && verify/reauth/scale.sh all && verify/reauth/lab.sh down     # 規模（約 2 分）
```

**規模（`scale.sh`）**: 高速再認証の文脈（aka-radius の Valkey の `reauth:{再認証 ID}`・`reauth:imsi:{IMSI}`・索引 `reauth:index`）の大きさを測る。

| 段 | 内容 |
|---|---|
| `subs`・`auth` | 加入者 200 人（`N`。IMSI は 440109999201001 から）を両側に登録し、1 人ずつ永続 ID のフル認証をする（奇数番は EAP-AKA、偶数番は EAP-AKA'） |
| `one` | 実物の文脈 1 件の大きさ（Valkey の `MEMORY USAGE`）、項目の名前と値の長さ、期限を、方式ごとにまとめる（値そのものは出さない） |
| `fill`・`check` | 実物と同じ形（キーの名前の長さ、項目の名前、値の長さ、期限、索引）の文脈を、Valkey の中の Lua で 20 万件（`COUNT`）作り、作った 1 件の大きさと形が実物と同じことを突き合わせる。作る間だけ、Valkey の自動のスナップショットと AOF の自動の書き直しを止める（子プロセスがある間に置かれた Hash は 64 バイト小さく数えられ、実物とそろわないため。作った後に戻す） |
| `measure`・`backup`・`restart`・`status`・`reauth` | メモリー（`used_memory`・`used_memory_rss`）の増分、キーの数、AOF とスナップショットの大きさ、`scripts/backup-valkey.sh` の時間、Valkey を起動し直したときの読み込みの時間、管理API `GET /status` の応答の時間と `reauthContextCount`、20 万件あるままでの実物の端末の役の高速再認証 |
| `restore`・`sum` | 参考として `scripts/restore-valkey.sh` の時間。数字のまとめと、VPS の規模の試験の実測（概要 §20.6）との足し算 |

- 作る文脈の IMSI（4401088 で始まる）は加入者として登録しない。鍵は長さだけを合わせた乱数で、開けない（数と大きさを見るためのもの）。
- 数字は `$WORK/scale/` に残り、`sum` だけをやり直せる。

**復旧（`recover.sh`）**: 端末の役を 2 つ使う。A（IMSI の末尾 1。EAP-AKA）は永続 ID を求められたら返す（eapaka_test の `permanent_id_policy: always`）。
B（末尾 2。EAP-AKA'）は、仮名を持っているときは永続 ID を返さない（`conservative`。始めの ID が永続 ID のときだけ返す。`deny` はいつも返さない）。
端末の役が持つ仮名と再認証 ID は、サーバーの側を戻しても変わらない。

| 段 | 場面 |
|---|---|
| `prep` | 加入者 A・B を両側に登録する |
| `r1` | aka-radius の Valkey の写し → A がフル認証で仮名と再認証 ID を受け取る → aka-radius の Valkey だけを戻す → A が再認証 ID で始める |
| `r2` | A が文脈を持った状態で写し → 高速再認証 2 回 → 戻す → A が新しい再認証 ID で始める。その後に、戻っていた古い文脈が残らないことを Valkey で見る。参考として、戻した後に使い終えた再認証 ID をもう一度使う |
| `r3` | aka-radius・aka-vecgen の Valkey の写しと、仮名の鍵のファイルの写し → 認証を 1 回進める → 両方の compose を `down -v`（Valkey のボリュームを消す）、鍵のファイルを消す → 鍵のファイルと両方の Valkey を写しから戻す → A が持っている仮名で始める（aka-vecgen の KEK は消さない） |
| `r4` | 鍵のファイルを新しい鍵（別の印）だけにして `SIGHUP` → B が再認証 ID・仮名で始める、A が再認証 ID で始める → 前の鍵の行を戻すと B が通ることを見る |
| `r5` | 発行が `both` のまま鍵のファイルを消して auth・acct を作り直す → 鍵のファイルを戻して作り直す |

- 出力は「PASS/FAIL 場面 確かめたこと」と、その間の auth のログの `event_id`（と `reason` など。ID と IMSI の値は出さない）。FAIL があれば終了コード 1。
- Valkey の写しと戻しは、ノードの台本（`lab.sh` の `backup`・`restore` の段）を使う。写しは `$WORK/backup/`。

## ケース

| ケース | 確かめること | 設定 |
|---|---|---|
| `full_aka`・`full_aka_prime` | フル認証。EAP-Success の Identifier（規則 R-04）と MSK | どれでも |
| `pseudonym_1_issue`〜`pseudonym_5_use_aka_prime` | 次の仮名を受け取る、仮名で始めると AKA-Identity なしでフル認証になる、仮名は使うたびに替わる | `pseudonym`（`pseudonym_1_issue`・`pseudonym_4_…` は再認証 ID を受け取らないことも見る） |
| `pseudonym_6_unknown`・`pseudonym_lost_key` | 読めない仮名・鍵を外した世代の仮名では、永続 ID を求められて通る | 鍵のファイルがあればどれでも |
| `reauth_id_unknown` | 知らない再認証 ID は、仮名か永続 ID、次に永続 ID を求められてフル認証になる | どれでも |
| `realmless_reauth_id`・`realmless_pseudonym` | realm のない再認証 ID・仮名（ほかの EAP サーバーが realm を付けずに渡した ID を持ったままの端末の役）も拒否されず、ID を求め直されてフル認証になる（aka-radius の設計概要 §17.1 の W1。結果は `results/realmless.txt`） | どれでも |
| `reauth_1_issue`〜`reauth_3_chain`、`reauth_9_…`〜`reauth_b_…` | 再認証 ID を受け取り、高速再認証が通り（MSK と Access-Accept の鍵の一致）、続けて通る。EAP-AKA' も | `both` |
| `reauth_4_reuse`・`reauth_7_after_failure` | 使用済みの再認証 ID、失敗した再認証の ID はフル認証になる | `both` |
| `reauth_5_counter_too_small` | 端末が AT_COUNTER_TOO_SMALL を返すと、同じ会話でフル認証になる | `both` |
| `reauth_6_corrupt_mac`・`reauth_8_wrong_counter` | 応答の AT_MAC・カウンターの誤りは拒否 | `both` |
| `issue_reauth_only` | 再認証 ID だけを受け取る | `reauth` |
| `reauth_falls_to_full`・`reauth_rejected` | 高速再認証をしない条件ではフル認証、加入者が停止中なら拒否 | 場面による（下） |
| `recover_reauth_lost_key` | 鍵のファイルを新しい鍵だけにした後、再認証 ID で始めると、仮名か永続 ID、次に永続 ID を求められてフル認証になる | `both`（`recover.sh` の R4） |
| `recover_no_permanent_reauth`・`recover_no_permanent_pseudonym` | 仮名を持っているときは永続 ID を返さない端末の役（`permanent_id_policy: conservative`）は、鍵を失った後は AKA-Client-Error を返して拒否される | `both`（R4） |
| `recover_no_permanent_key_back` | 同じ端末の役が、前の鍵の行を戻した後は、持っていた仮名で通る | `both`（R4） |
| `recover_reuse_after_restore` | 参考。Valkey を戻した後に、使い終えた再認証 ID をもう一度使う（合否にしない） | `both`（R2） |

eapaka_test に付いている参照のサーバー向けのケース（`testdata/interop/hostapd`）は、そのままでは 2 つ通らない。
`reauth_2_use` は EAP-Key-Name、`reauth_6_cross_method` は EAP-Nak での方式の切り替えを期待していて、どちらも aka-radius には入れていない。

## 結果（2026-12-06）

どれも aka-radius の作業ブランチ（仮名と高速再認証の実装）と eapaka_test `eb65722`。規則は既定（MUST は不合格にする）のまま。

- **実装の前**（`results/baseline.txt`。aka-radius `603f8c9`）: 仮名と再認証 ID は発行されない。フル認証も、EAP-Success の Identifier が規則 R-04 に合わず不合格になる（R-04 を警告に下げれば通る）。
- **仮名**（`results/pseudonym.txt`）: 9 件が通る。a のエッジで受け取った仮名を b とテナント 7 のエッジで使える。
  鍵の世代を足す（古い仮名は読め、次の仮名は新しい鍵）・外す（永続 ID を求めて通る）・壊れたファイルで `SIGHUP`（前の鍵のまま動く）。
- **高速再認証**（`results/reauth.txt`）: EAP-AKA・EAP-AKA' とも通る（違反 0）。場面ごとの結果:

  | 場面 | 結果 |
  |---|---|
  | a で受け取り、b で高速再認証 | 通る |
  | 別のテナントのエッジ t7 で再認証 ID を使う | フル認証になって通る（`tenant_changed`） |
  | 加入者を止める | 文脈が消え、再認証 ID は拒否。戻すとフル認証 |
  | ルールを変える | 文脈が消え、次はフル認証（`no_context`）。その後は高速再認証 |
  | 設定を `pseudonym`・`none` にする | 保存済みの再認証 ID はフル認証になる（`disabled`）。`none` でも発行済みの仮名は読む |
  | Valkey の文脈 | 鍵は包んで入っている。期限は 24 時間 |

- **Accounting と管理API**（`results/accounting.txt`）: Class のない Accounting でも、User-Name が仮名なら IMSI で集計される。
  User-Name が再認証 ID で Class もなければ IMSI は決まらない（Class があればセッションで決まる）。
  管理API の文脈の数・文脈を消す口・利用の口の再認証の回数。

## 規模と復旧の結果（2026-12-06〜07）

aka-radius `4f08a70`（発行は `both`、ほかは既定）、aka-vecgen `42f5f5d`、Valkey 9.1.2、eapaka_test `eb65722`。手元の PC の Docker での値。

- **規模**（`results/scale.txt`）:

  | 項目 | 値 |
  |---|---|
  | 文脈 1 件（実物。加入者 200 人） | `reauth:{再認証 ID}`（Hash、8 項目）は EAP-AKA 676 バイト・EAP-AKA' 753 バイト、`reauth:imsi:{IMSI}` は 80 バイト、索引は 1 要素あたり約 77 バイト。期限は 24 時間 |
  | 20 万件の増分 | `used_memory` 2.1 → 170.3 MiB（＋168.3 MiB ＝ 176.5 MB。1 件あたり 882 バイト）、`used_memory_rss` ＋193.0 MiB。Valkey を起動し直した後は `used_memory` 168.4 MiB・`used_memory_rss` 183.6 MiB |
  | ファイル | スナップショット（RDB）67.9 MiB、AOF は書き直した後 67.9 MiB（書き直す前は 120.4 MiB） |
  | 時間 | `backup-valkey.sh` 3.1 秒、起動し直しの読み込み 1.56 秒、`GET /status` 約 5 ミリ秒（`reauthContextCount` 200,200）、参考の `restore-valkey.sh` 22.1 秒 |
  | 20 万件あるままの高速再認証 | 通る |
  | VPS の規模の試験の実測との足し算 | 加入者 20 万だけの 94 MiB に足して 262.3 MiB、セッション約 27 万件があるときの最大 230 MiB に足して 398.3 MiB（418 MB。`maxmemory` 1 GB の 39%）。基準の 700 MB 以内 |

  - 机上の概算（100〜140 MB）より大きい。包んだ鍵の項目（108・146 文字）が Valkey の `hash-max-listpack-value`（64）より長く、Hash が hashtable の作りになるため。
  - スナップショットや AOF の書き直しの子プロセスがある間に置かれた Hash は 64 バイト小さく数えられる（起動し直すと大きいほうにそろう）。大きいほうにそろえて測った。

- **復旧**（`results/recovery.txt`）: R1〜R5 とも期待どおり（FAIL 0）。

  | 場面 | 結果（auth のログ） |
  |---|---|
  | R1 Valkey を戻した後の再認証 ID | 文脈がなく（`REAUTH_FALLBACK`、`reason` は `no_context`）、仮名か永続 ID を求められ、仮名を読めて（`PSEUDONYM_ACCEPTED`）フル認証で通る。再同期なし |
  | R2 文脈のある写しに戻す | 写しの時点の文脈が戻る。端末の新しい再認証 ID は `no_context` でフル認証になり、そのフル認証で古い文脈は消えて、その IMSI の文脈は 1 つになる |
  | R3 データ面を作り直す | 鍵のファイルと両方の Valkey を写しから戻すと、写しの後に受け取った仮名でもフル認証で通る。再同期（`EAP_RESYNC_CHALLENGE`）が 1 回。消してから起動し終えるまで 65 秒（加入者 2 人） |
  | R4 鍵を失って新しい鍵で始める | 文脈は開けず（`REAUTH_FALLBACK`、`unreadable`）、仮名は読めない（`PSEUDONYM_UNREADABLE`、`unknown_key`）。永続 ID を返す端末の役は、永続 ID のフル認証で通る。返さない端末の役は拒否され、`EAP_CLIENT_ERROR`（WARN。`requested` は `permanent_id`、`error_code` は 0、`imsi` は空）が出る。`EAP_IDENTITY_INVALID` は出ない。前の鍵の行を戻すと、持っていた仮名で通る |
  | R5 `both` で鍵のファイルがない | auth は `PSEUDONYM_KEYS_LOAD_ERR`（ERROR。`required` は true）を出して終了コード 1 で終わり、起動と終了を繰り返す。acct は起動する（`PSEUDONYM_KEYS_NONE`）。鍵のファイルを戻して作り直すと起動する |

  - 参考（R2）: Valkey を戻すと、写しの後に使い終えた再認証 ID の文脈も戻るので、その ID をもう一度使うと高速再認証が通る（同じカウンターの値がもう一度使われる）。
    実物の端末は使い終えた ID を持たないので、端末の役に注入して確かめた。

## Chargeable-User-Identity（cui.sh。2026-12-30）

aka-radius の Chargeable-User-Identity（CUI。RFC 4372。aka-radius の設計概要 §8.7）を、同じ検証環境で通す。

```bash
export WORK=<作業場所>   # $WORK/bin/eapaka_test を置いておく
RADIUS_SRC=<aka-radius の作業ツリー> RADIUS_IMAGE_TAG=<イメージのタグ> verify/reauth/cui.sh
verify/reauth/lab.sh down
```

- エッジの代わりを 2 つ足した（どちらもテナント 42）。c は「CUI を求める AP」（Access-Request に、値が NUL 1 オクテットの CUI を足す）、d は Operator-Name も足す。
  eapaka_test は任意の属性を送れないので、エッジの代わりの書き換え（`addAttribute`）で足す。ホストからは 16812・17812（認証）。
  radsecproxy の書き換えは、数字で始まる値を数として扱う。文字列にするには先頭に `'` を付ける（刻印の `'42` と同じ）。
- 加入者のルールはテナント 42 だけにする（`ONE_TENANT=1`。管理API の今の回転の値は、ルールのテナントが 1 つのときだけ出る）。
- Access-Accept に CUI が付いて AP の役まで届いたかは、eapaka_test の記録（`dump_radius_attrs`。属性の番号と長さ）で見る（`cases/cui_full.yaml`）。
- Accounting は `acct.py` が CUI（と Operator-Name）を付けて、CUI を足さないエッジの代わり a に送る（属性 89・126 が、エッジの代わりをそのまま通ることの確かめを兼ねる）。

結果は 29 項目すべて合格（[results/cui.txt](results/cui.txt)）。確かめたこと:

| 場面 | 確かめたこと |
|---|---|
| 返す条件 | 既定（`requested`）では、CUI を求めない AP には返さず、求める AP には返す。`off` は返さない、`always` は求められていなくても返す |
| 回転の値 | `~` で始まる 23 文字。同じ期間のもう一度の認証は同じ値。Operator-Name が付くと別の値。管理API の加入者の今の値と同じ |
| 固定の値 | 決めた値をそのまま返す（Operator-Name が付いていても同じ値）。求めない AP には返さない |
| 逆引き | 回転の値から加入者・期間・範囲、固定の値から加入者を引ける。Operator-Name つきの値は、指定したときだけ範囲が合う。ノードの上のコマンド `cui decode` と監査ログ |
| セッション | 返した CUI と Operator-Name が残る |
| Accounting | User-Name が匿名で Class がなくても、CUI から IMSI を決める。Operator-Name の合わない回転の値は使わない（WARN）。ほかのテナントのエッジから届いた固定の値・回転の値も使わない |
| 高速再認証 | 高速再認証の Access-Accept にも同じ値を返す。CUI の設定だけを変えても高速再認証は続き、次から新しい設定の値を返す |
| 鍵がないとき | 起動し、WARN を出す。固定の値は返し、回転の値は返さない（Accept は返す）。鍵を戻して `SIGHUP` で読み直すと、前と同じ値に戻る |

## ここで確かめていないこと

- CUI: 実機の AP（CUI を求める設定、Accounting に付けるか）、本物のエッジ（RadSec）を通すこと、期間の区切り（日本時間の 0 時）をまたぐ場面は、ここでは確かめていない。VPS の aka-radius と実機の AP で確かめた（[vps/README.md](vps/README.md) の「Chargeable-User-Identity を実機の AP で確かめる」）。
- 実機の端末と AP（端末が仮名と再認証 ID をどう使うか、長さと文字をそのまま返すか、AP が Accounting に付ける User-Name と Class）。
- RadSec（TLS）で受ける本物のエッジ、VPS。
- 規模: 認証を流しながらの計測（文脈は Lua で作った。実物の認証は 200 人分と、20 万件あるままの 1 回）、VPS での時間（バックアップ・読み込み・戻しは、手元の PC での値）。
- 復旧: aka-vecgen の KEK を失う場面、鍵のファイルの写しが古い場面（写しの後に足した鍵）、User-Name が仮名の Accounting の鍵を失った後の扱い、実機の端末。
