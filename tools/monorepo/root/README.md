# MVP セット（モノリポ）

SIM 認証（EAP-AKA）による Wi-Fi 認証の MVP セットを、1 つのリポジトリにまとめたもの。もとは 7 つのリポジトリで、中身を変えずに、履歴つきで取り込んである。

| ディレクトリ | 中身 |
|---|---|
| `aka-mvpset/` | 要件・構成・契約・設計・試験・組み合わせの正本。配置の部品（`deploy/`）と手順書（`docs/deployment.md`）もここ |
| `aka-vecgen/` | 認証ベクターの取得先 |
| `aka-radius/` | RADIUS（認証と Accounting） |
| `aka-provisioner/` | 管理面の中継 |
| `aka-ossbss/` | 管理の画面と台帳 |
| `radsec-edge/` | RadSec の受け口（エッジ） |
| `radsec-ca/` | 独立 CA |

読み始めるのは `aka-mvpset/README.md` と `aka-mvpset/docs/requirements-overview.md`。

## 今の決まり（開発をこのリポジトリに切り替えるまで）

- **7 つのディレクトリの中は、直接直さない。** 直すときは、もとのリポジトリで直して、取り込み直す（`aka-mvpset/tools/monorepo/README.md`）。
- 取り込んだコミットは `IMPORT.txt` にある。もとのコミットは、ハッシュのままこのリポジトリに入っている（`git show <もとのコミット>` が使える。文書に出てくるコミットもそのまま引ける）。
- もとのリポジトリのタグは `<ディレクトリの名前>/<タグ>` の名前で入っている（例 `aka-radius/mvpset-v1.4.0`）。
- ディレクトリごとの `.github/` は動かない（GitHub はルートの `.github/` だけを読む）。ノードごとの CI は、開発を切り替えるときに作り直す。

## イメージの束を作る

ルートのワークフロー `build-images` を手で動かすか、`mvpset-v*` のタグを push する。束の使い方は `aka-mvpset/docs/deployment.md` §7。

ワークフローは、最初に `aka-mvpset/tools/monorepo/verify.sh` で、ディレクトリの中身が取り込んだコミットと同じであることを確かめる。違えば束を作らない。
