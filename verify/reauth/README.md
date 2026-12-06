# 仮名認証と高速再認証の手元の通し（verify/reauth）

aka-radius の仮名認証と高速再認証（aka-radius の設計概要 §8.5・§8.6）を、手元の Docker で確かめる道具と結果。
試験の道具 [eapaka_test](https://github.com/oyaguma3/eapaka_test) を端末と AP の役にして、エッジの代わりの radsecproxy を通して aka-radius に認証を流す。

実機（AP と端末）と VPS での確かめは、ここには含まない。

## 作り

```
eapaka_test ──UDP──▶ エッジの代わり a（テナント 42）─┐
（AP と端末の役）      エッジの代わり b（テナント 42）─┼─UDP─▶ aka-radius（auth・acct）──mTLS──▶ aka-vecgen
acct.py ────UDP──▶ エッジの代わり t7（テナント 7） ─┘
```

- エッジの代わりは、本物のエッジと同じイメージの radsecproxy。UDP で受けてテナントの刻印（Vendor-Specific 32473/1）を付け、UDP で auth・acct へ送る。
  本物のエッジは RadSec（TLS）で受けるが、刻印の付け方と、EAP の中身と User-Name を素通しにする点は同じ。
- a と b は同じテナントの別のエッジ（フル認証と高速再認証が別のエッジを通る場面）、t7 は別のテナントのエッジ（刻印のテナントが変わる場面）。
  ホストからは 127.0.0.1 の 13812・14812・15812（認証）と 13813・14813・15813（Accounting）。
- 加入者は試験用の 1 件（IMSI 440109999200001。鍵は eapaka_test の試験の値）。ルールはテナント 42 と 7。

## ファイル

| ファイル | 内容 |
|---|---|
| `lab.sh` | 検証環境を立てる・動かす・片付ける（下の「段」） |
| `compose.radius.yaml`、`compose.vecgen.yaml` | aka-radius・aka-vecgen の compose に重ねる設定（エッジの代わり 3 つ、アドレス） |
| `acct.py` | AP の役として Accounting-Request を 1 つ送る（User-Name に仮名や再認証 ID を入れる。標準ライブラリだけ） |
| `cases/` | eapaka_test のケース（この検証環境の加入者で動く形。期待は aka-radius の動き） |
| `results/` | 結果（`baseline.txt` 実装の前、`pseudonym.txt` 仮名、`reauth.txt` 高速再認証、`accounting.txt` Accounting と管理API） |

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
| `sub` | 加入者を aka-vecgen と aka-radius に登録する |
| `probe-check` | `up`・`sub` の後に、外形監視（`deploy/probe`）と同じ形の認証を eapaka_test の規則の既定のまま流し、通らなければ失敗で終わる。束を作る CI（`build-images.yml`）が、束の aka-vecgen・aka-radius・eapaka_test の組み合わせを確かめるのに使う（`AKA_SRC` に 3 つのリポジトリを置いたディレクトリを渡す）。v1.2.0 までの aka-radius のイメージ（`RADIUS_IMAGE_TAG`）で流すと、EAP-Success の Identifier の規則（R-04）で落ちる |
| `run <名前> [ポート] [ケース...]` | eapaka_test でケースを流す。結果は `$WORK/run/<名前>/`（`report.xml`、`trace.log`）。`CONFORMANCE_RULES='{ R-04: warn }'` で規則の扱いを上書きできる |
| `issue <none\|pseudonym\|reauth\|both>` | 端末に渡す次の ID の設定を変えて auth を作り直す |
| `recreate` | auth・acct・admin を今のイメージで作り直す（Valkey と加入者は残る） |
| `key <印>`・`hup` | 仮名の鍵のファイルに新しい鍵を足す・auth に `SIGHUP` を送る |
| `rapi <メソッド> <パス> [本文]` | aka-radius の管理API を呼ぶ |
| `valkey <コマンド...>` | aka-radius の Valkey にコマンドを送る |
| `authlog <event_id の正規表現>`・`logs` | auth のログの該当の行・`event_id` ごとの数 |

- ケースは保存した ID（`$WORK/run/ids.json`）を続けて使うので、順に流す（例: `reauth_1_issue` → `reauth_2_use` → `reauth_3_chain`）。
- 1 つのケースだけを流したときは PASS・FAIL の行が出ない。終了コードと `report.xml` の `failures` を見る。
- 手元に sudo がない前提で、コンテナ（UID 65532）が読むファイルを試しの間だけ 644・777 にしている。

## ケース

| ケース | 確かめること | 設定 |
|---|---|---|
| `full_aka`・`full_aka_prime` | フル認証。EAP-Success の Identifier（規則 R-04）と MSK | どれでも |
| `pseudonym_1_issue`〜`pseudonym_5_use_aka_prime` | 次の仮名を受け取る、仮名で始めると AKA-Identity なしでフル認証になる、仮名は使うたびに替わる | `pseudonym`（`pseudonym_1_issue`・`pseudonym_4_…` は再認証 ID を受け取らないことも見る） |
| `pseudonym_6_unknown`・`pseudonym_lost_key` | 読めない仮名・鍵を外した世代の仮名では、永続 ID を求められて通る | 鍵のファイルがあればどれでも |
| `reauth_id_unknown` | 知らない再認証 ID は、仮名か永続 ID、次に永続 ID を求められてフル認証になる | どれでも |
| `reauth_1_issue`〜`reauth_3_chain`、`reauth_9_…`〜`reauth_b_…` | 再認証 ID を受け取り、高速再認証が通り（MSK と Access-Accept の鍵の一致）、続けて通る。EAP-AKA' も | `both` |
| `reauth_4_reuse`・`reauth_7_after_failure` | 使用済みの再認証 ID、失敗した再認証の ID はフル認証になる | `both` |
| `reauth_5_counter_too_small` | 端末が AT_COUNTER_TOO_SMALL を返すと、同じ会話でフル認証になる | `both` |
| `reauth_6_corrupt_mac`・`reauth_8_wrong_counter` | 応答の AT_MAC・カウンターの誤りは拒否 | `both` |
| `issue_reauth_only` | 再認証 ID だけを受け取る | `reauth` |
| `reauth_falls_to_full`・`reauth_rejected` | 高速再認証をしない条件ではフル認証、加入者が停止中なら拒否 | 場面による（下） |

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

## ここで確かめていないこと

- 実機の端末と AP（端末が仮名と再認証 ID をどう使うか、長さと文字をそのまま返すか、AP が Accounting に付ける User-Name と Class）。
- RadSec（TLS）で受ける本物のエッジ、VPS、Valkey を戻した後の動き、文脈のメモリーの量。
