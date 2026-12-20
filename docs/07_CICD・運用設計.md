# 07. CI/CD・運用設計

## 1. ブランチ戦略

- `main` に PR でマージする（直接 push しない）。
- `main` へのマージで dev に自動反映。prod は GitHub Environments の承認後に反映。

## 2. ワークフロー

| ワークフロー | トリガー | 内容 |
|---|---|---|
| `backend-ci` | PR（`backend/**`） | ruff、mypy、pytest |
| `frontend-ci` | PR（`frontend/**`） | lint、型チェック、ビルド |
| `infra-plan` | PR（`infra/**`） | fmt -check、validate、tflint、plan。結果を PR にコメント |
| `infra-apply` | main へのマージ（`infra/**`） | plan を保存し、Environment の承認後に apply |
| `app-deploy` | main へのマージ（`backend/**`） | 下記のデプロイ手順 |
| `frontend-deploy` | main へのマージ（`frontend/**`） | ビルド → S3 同期 → CloudFront の invalidation |

前回の反省から、次を守る。

- `terraform fmt` の失敗は CI の失敗にする（`continue-on-error` を使わない）。
- `apply -auto-approve` を push で直接実行しない。保存した plan ファイルを承認後に apply する。
- AWS 認証は OIDC のみ。アクセスキーを GitHub Secrets に置かない。

### 2.1 infra-plan / infra-apply の詳細

| 項目 | infra-plan（`.github/workflows/infra-plan.yml`） | infra-apply（`.github/workflows/infra-apply.yml`） |
|---|---|---|
| トリガー | main への PR（`infra/**` などの変更時） | main への push（`infra/envs/**`、`infra/modules/**`）、手動実行 |
| IAM ロール | `aws-cost-analyzer-gha-plan`（ReadOnly） | `aws-cost-analyzer-gha-apply-dev` |
| OIDC の sub | `repo:wadacchi@7830766/aws_cost_app@1491185964:pull_request` | `repo:wadacchi@7830766/aws_cost_app@1491185964:environment:dev-infra` |
| 内容 | fmt / validate / tflint → plan → PR にコメント（同じコメントを更新） | 承認待ち → plan → 変更があれば apply |
| フォークからの PR | plan ジョブを実行しない（AWS の認証を渡さない） | 対象外 |
| 同時実行 | 同じ PR の古い実行をキャンセル | 環境ごとに 1 つずつ（キャンセルしない） |

- Terraform のバージョンは `.terraform-version` から読む（ローカルの tenv と同じ）。
- `infra/bootstrap` は CI で fmt / validate / tflint のみ行い、apply はローカルで行う。
- このリポジトリは GitHub の immutable subject 形式（`use_immutable_subject: true`）のため、OIDC の sub に数値 ID が付く（`repo:<owner>@<owner_id>/<repo>@<repo_id>:...`）。信頼ポリシーもこの形式で書く。現在の形式は `https://api.github.com/repos/wadacchi/aws_cost_app/actions/oidc/customization/sub` で確認できる。

### 2.2 GitHub リポジトリの設定（初回のみ）

リポジトリ: `wadacchi/aws_cost_app`（パブリック）

| 設定箇所 | 設定 |
|---|---|
| Settings → Secrets and variables → Actions → Variables | `AWS_PLAN_ROLE_ARN` = `arn:aws:iam::682236933002:role/aws-cost-analyzer-gha-plan` |
| Settings → Environments → `dev-infra` | Required reviewers に自分を追加。Deployment branches は `main` のみ。Variable `AWS_ROLE_ARN` = `arn:aws:iam::682236933002:role/aws-cost-analyzer-gha-apply-dev` |
| Settings → Environments → `dev` | Deployment branches は `main` のみ。Variable `AWS_ROLE_ARN` = `arn:aws:iam::682236933002:role/aws-cost-analyzer-gha-deploy-dev` |
| Settings → Rules → Rulesets（`main`） | PR 必須、ステータスチェック必須（`fmt / validate / tflint`、`plan (dev)`）、force push 禁止、削除禁止 |
| Settings → Actions → General | 「Fork pull request workflows from outside collaborators」を「Require approval for all outside collaborators」にする |

ロール ARN は秘密情報ではないため Secrets ではなく Variables に置く。

## 3. アプリのデプロイ手順（app-deploy）

```mermaid
flowchart LR
    A[テスト] --> B[イメージ build<br/>linux/arm64]
    B --> C[ECR push<br/>tag = git SHA]
    C --> D[新タスク定義を登録]
    D --> E[migrate を RunTask<br/>終了コードを確認]
    E -->|成功| F[API サービス更新]
    E -->|失敗| X[中止して通知]
    F --> G[安定待ち<br/>失敗時は自動ロールバック]
```

- イメージタグは git SHA。`latest` は使わない。
- マイグレーションは後方互換を保つ（カラム削除は 2 回のデプロイに分ける）。
- ingest タスク定義も同じイメージに更新する。

## 4. 監視・アラート

通知先: SNS → メール。

| 対象 | 条件（初期値） |
|---|---|
| ALB | ターゲットの 5xx が 5 分間で 5 回以上 |
| ALB | 正常なターゲット数が 0 |
| ECS | API サービスの実行中タスク数が desired 未満の状態が 5 分継続 |
| RDS | 空きストレージ 2 GB 未満、CPU 80% 超が 15 分継続 |
| 取り込み | ingest タスクが非 0 で終了（EventBridge のタスク状態変更イベント） |
| 取り込み | 26 時間以上成功していない（アプリがカスタムメトリクスを出す） |
| Bedrock | 1 日の呼び出し回数・トークン数が閾値超過 |
| Budgets | 月額予算の 80% / 100% |

### ログ

- アプリは JSON 形式の構造化ログを出す（リクエスト ID、ユーザー ID、処理時間）。
- Bedrock 呼び出しはモデル ID、トークン数、処理時間をログに出す。プロンプト本文は出さない。

## 5. 運用手順

| 作業 | 手順 |
|---|---|
| 手動取り込み | 画面の「取り込み」ボタン（admin）、または `make ingest ENV=dev` |
| DB に接続 | `make db-tunnel ENV=dev`（ECS Exec / SSM ポートフォワード） |
| コンテナに入る | `make exec ENV=dev` |
| ロールバック | 前の SHA で `app-deploy` を再実行（workflow_dispatch） |
| dev の停止 / 起動 | Scheduler で自動。手動は `make dev-stop` / `make dev-start` |
| dev の削除 | `make destroy ENV=dev` |
| ユーザーの招待 | `make invite ENV=dev EMAIL=<メール> GROUP=viewer`（下記） |
| ユーザーの無効化 | `make disable-user ENV=dev EMAIL=<メール>` |

`Makefile` にコマンドを集約し、README に CLI を長々と書かない。

### ユーザーの招待（管理者のみ）

`make invite` の中身は次の 2 コマンド。User Pool ID は Terraform の出力から取得する。

```bash
POOL_ID=$(terraform -chdir=infra/envs/dev output -raw cognito_user_pool_id)

aws cognito-idp admin-create-user --user-pool-id "$POOL_ID" \
  --username "$EMAIL" \
  --user-attributes Name=email,Value="$EMAIL" Name=email_verified,Value=true \
  --desired-delivery-mediums EMAIL

aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL_ID" \
  --username "$EMAIL" --group-name "$GROUP"
```

- 相手には仮パスワード付きの招待メールが届き、初回ログイン時にパスワードを変更する。
- 最初の管理者（自分）も、apply 後に同じ手順で `GROUP=admin` として作成する。
- Cognito のコンソール（ユーザープール →「ユーザーを作成」→「グループ」に追加）でも同じことができる。
- 権限の変更はグループの付け替えで行う。反映は次回のトークン更新時（最大 1 時間）。

## 6. 障害時の確認順

1. CloudWatch アラームの通知内容
2. ECS サービスのイベント（タスクの停止理由）
3. CloudWatch Logs（リクエスト ID で検索）
4. `ingest_jobs` テーブルの `status` と `error`
