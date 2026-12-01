# aka-ossbss を上げる前の写しでの確かめ（verify/upgrade）

aka-ossbss を新しい版に上げる前に、本番の DB の写しで移行と画面を確かめる。管理面のノードの上に、本番から切り離した一時の環境（専用の `--internal` のネットワーク、一時の PostgreSQL と KEK、aka-provisioner に届かない宛先、トンネルなし）を作る。課金の締めの写しの台本（`verify/scale/charging-copy.sh`）と同じ形。

| ファイル | 内容 |
|---|---|
| `ossbss-copy.sh` | 管理面のノードの上で動かす台本（段は先頭の説明） |

```bash
# 新しい版のイメージを手元で作って管理面に送る（例: v1.1.0 の aka-ossbss）
git -C ~/projects/aka-ossbss archive <コミット> | tar -x -C <作業>
docker build --build-arg VERSION=<短いコミット> -t aka-ossbss-v110:<短いコミット> <作業>
docker save aka-ossbss-v110:<短いコミット> | gzip -1 | ssh -F ~/aka-deploy/ssh_config aka-mgmt 'gunzip | docker load'
ssh -F ~/aka-deploy/ssh_config aka-mgmt 'cat > /var/tmp/aka-upg.sh && chmod 700 /var/tmp/aka-upg.sh' < verify/upgrade/ossbss-copy.sh
R="ssh -F $HOME/aka-deploy/ssh_config aka-mgmt NEW=aka-ossbss-v110:<短いコミット> /var/tmp/aka-upg.sh"
$R setup <システム管理者のメール>; $R counts; $R compose < ~/projects/aka-ossbss/compose.yaml
$R start old; $R pages; $R stop          # 今の版で写しの画面を開く（比べるため）
$R migrate; $R start new; $R pages; $R stop
$R start old; $R logs 20; $R stop        # 移行した DB を今の版が断ること
$R start new login <argon2 の値>; $R logs 100; $R stop   # 顧客の入口を開いたときのハッシュの時間
$R clean
```

## 結果: v1.0.0 から v1.1.0（2026-12-01。確認事項 VT2）

VPS の管理面（KAGOYA、4 コア・Xeon Silver 4416+、4 GB）で、v1.0.0 の本番の DB（20 万回線・1,152 テナントの規模の試験のデータを載せたもの）の写しに、aka-ossbss `09c91c6`（v1.1.0 のコード）を当てた。本番には触れていない（外形監視は 2 スロットとも成功のまま、警告 0）。

| 見たもの | 結果 |
|---|---|
| 写し | `pg_dump` 20.3 MB・2.6 秒、戻すのに 7.1 秒、DB 358 MB（スキーマの版 7、テナント 1,152、回線 210,006、アカウント 2、監査ログ 418,582、課金の事実 411,345） |
| compose | 新しい `compose.yaml` を本番の `.env`（`OSSBSS_LOGIN_*` なし）で読める。足した設定はどれも既定の値がある |
| 移行 | `aka-ossbss migrate` で 0008・0009・0010 が 1 つのトランザクションで通った（コンテナの起動を含めて 0.4 秒）。既存のアカウント 2 件に `user_handle` が入り（重なりなし）、ログインの表は空 |
| 起動 | 顧客の入口を開かない設定のまま、運用の入口（8446）だけで待ち受ける（`customer entrance` の行なし）。aka-provisioner に届かない WARN のほかに WARN・ERROR なし |
| 画面 | 運用の入口の 16 の画面（ダッシュボード、加入者の一覧・テナントで絞った一覧・詳細、テナント、アカウント、ジョブ、突き合わせ、課金、エッジ、RadSec、監査ログ）が、移行の前（v1.0.0）と同じく 200 で、時間も同じ程度（1 画面 0.2〜0.4 秒。台本の wget のコンテナの起動を含む）。認可ポリシーの画面だけは、前後とも下流に届かないので 502（下流から読む画面のため。想定どおり） |
| 戻す | 移行した DB では v1.0.0 は `the database schema (version 10) is newer than this program (version 7)` で起動しない。v1.0.0 に戻すときは、上げる前のバックアップから戻す（aka-ossbss の運用ガイド 12 章） |
| 戻しの SQL | 新しい `restore-db.sh` が足した行（ログインのセッションと途中の状態を空にする）が、移行した写しで通る |
| ハッシュの時間 | 一時の環境だけで顧客の入口を開き、起動のログの `password hash` を 3 回ずつ測った。下の表 |

argon2id の 1 回の計算の時間（ms、3 回）。運用ガイド 2.3 の目安は 300〜500 ms。既定の `m=65536,t=3,p=4` は約 0.1 秒で、目安より速い。

| `OSSBSS_LOGIN_ARGON2` | 時間 |
|---|---|
| `m=65536,t=3,p=4`（既定） | 102・114・97 |
| `m=65536,t=6,p=4` | 193・179・194 |
| `m=65536,t=8,p=4` | 245・234・266 |
| `m=65536,t=10,p=4` | 284・272・297 |
| `m=65536,t=12,p=4` | 334・325・300 |
| `m=131072,t=4,p=4` | 261・254・287 |
| `m=131072,t=5,p=4` | 311・359・339 |
| `m=131072,t=6,p=4` | 345・339・377 |

値を決めるのは顧客の入口を開くとき（同時に 4 件まで計算するので、`m=131072` なら最大 512 MiB を使う）。候補は `m=65536,t=12,p=4` か `m=131072,t=6,p=4`。

一時の環境（コンテナ・ボリューム・ネットワーク・写し・KEK）と、管理面と手元の一時のイメージは消した。
