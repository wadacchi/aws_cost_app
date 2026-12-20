# 06. インフラ設計（Terraform）

## 1. 方針

- `terraform apply` 1 回で 1 環境が揃う。ARN のコピーや事前の手動作成をしない。
- リソース ID は直書きしない。モジュールの出力を参照で受け渡す。
- dev は NAT を置かず固定費を抑える。prod は Private Subnet + NAT。
- 他サービスとリソース（VPC、RDS、Secret）を共有しない。

## 2. 前提となる AWS アカウント

| 項目 | 内容 |
|---|---|
| デプロイ先アカウント | 682236933002（AWS Organizations のメンバーアカウント） |
| 管理アカウント | 042040773565 |
| CLI プロファイル | `swada-dev-admin`（IAM Identity Center） |
| 既存 VPC | デフォルト VPC（172.31.0.0/16）のみ。前回のサービスの VPC は残っていない |
| GitHub OIDC プロバイダー | 作成済み（service_03）。Terraform では `data` で参照し、新規作成しない |
| Cost Explorer | メンバーアカウントから `GetCostAndUsage` を呼べることを確認済み |
| コスト配分タグ | メンバーアカウントでは有効化できない。管理アカウントで有効化する（8 章） |

## 3. ドメイン・DNS

### 3.1 現状（2026-12-10 確認）

| ホストゾーン | 場所 |
|---|---|
| `swada-test-domain.com` | このアカウントにはない（NS は Route 53。別アカウントで管理） |
| `dev.swada-test-domain.com` | このアカウント（Z0249911YKNBW4MEBSIC） |
| `dev-service02.swada-test-domain.com` | このアカウント（前回の service_02 用） |

### 3.2 使用するドメイン

| 環境 | FQDN | ホストゾーン |
|---|---|---|
| dev | `cost.dev.swada-test-domain.com` | 既存の `dev.swada-test-domain.com` |
| prod | 後回し（12 章） | |

- 既存の `dev.swada-test-domain.com` ゾーンにレコードを追加するだけなので、親ゾーン（別アカウント）の作業は不要。
- 画面と API は同じ FQDN に置き、`/api/*` で振り分ける（CORS 不要）。
- ホストゾーンは Terraform で作らず、`data "aws_route53_zone"` で参照する。`terraform destroy` でゾーンが消えないようにするため。

```hcl
data "aws_route53_zone" "this" {
  name = var.hosted_zone_name   # "dev.swada-test-domain.com"
}
```

### 3.3 Terraform で作るレコード

| レコード | 種類 | 用途 |
|---|---|---|
| ACM の DNS 検証用 CNAME | CNAME | CloudFront 用証明書（us-east-1）の検証 |
| `cost.dev.swada-test-domain.com` | A / AAAA（エイリアス） | CloudFront |

ACM の DNS 検証は `aws_acm_certificate`（us-east-1 provider）、`aws_route53_record`、`aws_acm_certificate_validation` で apply 内に完了させる。前回のように Outputs を見て手で CNAME を追加する作業はなくなる。

## 4. ネットワーク

| 項目 | dev | prod |
|---|---|---|
| VPC CIDR | 10.20.0.0/16 | 10.30.0.0/16 |
| AZ | 2（ALB の要件） | 2 |
| ECS の配置 | Public Subnet（パブリック IP あり、SG で ALB からのみ受信） | Private Subnet |
| 外向き通信 | Internet Gateway | NAT Gateway × 1 |
| S3 Gateway Endpoint | あり（無料） | あり（無料） |
| RDS | Private Subnet | Private Subnet |
| ALB | 内部 ALB（CloudFront VPC Origin から接続） | 同左 |

切り替えは `var.ecs_in_public_subnet` と `var.enable_nat_gateway` で行う。

### サブネット（dev）

| サブネット | AZ | CIDR | 配置するもの |
|---|---|---|---|
| public-1a | ap-northeast-1a | 10.20.0.0/24 | ECS（dev のみ） |
| public-1c | ap-northeast-1c | 10.20.1.0/24 | ECS（dev のみ） |
| private-1a | ap-northeast-1a | 10.20.10.0/24 | RDS、内部 ALB |
| private-1c | ap-northeast-1c | 10.20.11.0/24 | RDS、内部 ALB |

- ルートテーブルは Public 用（0.0.0.0/0 → IGW）と Private 用（dev は外向きルートなし）の 2 つ。
- デフォルト SG はルールを空にし、使わせない。
- Public Subnet の `map_public_ip_on_launch` は false。パブリック IP は ECS の `assign_public_ip` で明示的に付ける。
- VPC フローログは MVP では作らない。CloudWatch Logs に送る IAM ロールに `logs:DescribeLogGroups` が必要で、bootstrap のバウンダリに含まれていないため。monitoring モジュールを作るときに、バウンダリの更新とあわせて検討する。

Interface 型 VPC Endpoint は、必要数（ECR api/dkr、Logs、Secrets Manager、Bedrock Runtime、ECS 関連）を考えると NAT より高くなるため MVP では使わない。Cost Explorer の VPC Endpoint の有無は構築時に確認する。

### セキュリティグループ

| SG | 受信 | 送信 |
|---|---|---|
| alb | CloudFront の VPC Origin 用 SG / マネージドプレフィックスリストから 443 | ecs-api へ 8000 |
| ecs-api | alb から 8000 | 443（AWS API）、rds へ 5432 |
| ecs-batch | なし | 443（AWS API）、rds へ 5432 |
| rds | ecs-api、ecs-batch から 5432 | なし |

SSH（22）はどこにも開けない。

## 5. ディレクトリ構成

```
infra/
├── bootstrap/                 # 最初に 1 回だけローカルで apply（state はローカル）
│   ├── main.tf                # state 用 S3、デプロイ用 IAM ロール（OIDC プロバイダーは既存を data で参照）
│   └── outputs.tf
├── modules/
│   ├── network/               # VPC、サブネット、IGW、NAT（任意）、S3 Endpoint、ルート
│   ├── database/              # RDS、パラメータグループ、KMS、削除保護
│   ├── auth/                  # Cognito User Pool、App Client
│   ├── app/                   # ECR、ECS クラスター・API サービス、内部 ALB、IAM、ログ
│   ├── batch/                 # 取り込み・マイグレーションのタスク定義、Scheduler、IAM
│   ├── edge/                  # CloudFront、VPC Origin、S3（フロント）、WAF、ACM（us-east-1）
│   └── monitoring/            # CloudWatch Alarm、SNS、Budgets、ダッシュボード
└── envs/
    ├── dev/
    │   ├── main.tf            # 各モジュールの呼び出し
    │   ├── backend.tf         # S3 backend（key = dev/terraform.tfstate）
    │   ├── providers.tf       # aws（ap-northeast-1）と aws.us_east_1
    │   └── terraform.tfvars   # 機密を含まない値のみ
    └── prod/
```

- state は環境ごとに分ける。backend は S3 の `use_lockfile = true`（DynamoDB 不要）。
- CloudFront 用の ACM と WAF は `providers = { aws = aws.us_east_1 }` で同じ apply 内に作る。
- モジュールのバージョンは同一リポジトリ内の相対パス参照（MVP）。

`envs/dev/terraform.tfvars` の例:

```hcl
environment          = "dev"
aws_profile          = "swada-dev-admin"   # ローカル実行時のみ。CI は OIDC
hosted_zone_name     = "dev.swada-test-domain.com"
domain_name          = "cost.dev.swada-test-domain.com"
vpc_cidr             = "10.20.0.0/16"
ecs_in_public_subnet = true
enable_nat_gateway   = false
bedrock_model_chat   = "jp.anthropic.claude-haiku-4-5-20251001-v1:0"
bedrock_model_report = "jp.anthropic.claude-sonnet-4-6"
alert_email          = "<通知先メールアドレス>"
```

## 6. 主要リソース

### database

| 項目 | dev | prod |
|---|---|---|
| エンジン | PostgreSQL 16 | 同左 |
| インスタンス | db.t4g.micro | db.t4g.small |
| Multi-AZ | なし | なし（MVP）→ 必要時に有効化 |
| マスターパスワード | `manage_master_user_password = true`（RDS が Secrets Manager で管理・ローテーション） | 同左 |
| 削除保護 | なし | あり |
| 最終スナップショット | 取らない | 取る |
| バックアップ保持 | 1 日 | 7 日 |
| 暗号化 | KMS | KMS |

アプリ用の DB ユーザーはマスターユーザーと分け、マイグレーションタスクで作成する。

### auth（Cognito）

| 項目 | 設定 |
|---|---|
| サインアップ | 管理者のみ（`admin_create_user_config.allow_admin_create_user_only = true`） |
| サインイン ID | メールアドレス |
| 招待メール | Cognito の標準送信（1 日の送信数に上限あり。少人数なので SES は使わない） |
| 仮パスワードの有効期限 | 7 日 |
| パスワードポリシー | 12 文字以上、英大文字・小文字・数字を含む |
| MFA | 任意（TOTP）。admin グループのユーザーは設定を推奨 |
| グループ | `admin`、`viewer` |
| App Client | パブリッククライアント（シークレットなし）、認可コード + PKCE |
| ログイン画面 | Cognito のマネージドログイン（Cognito のプレフィックスドメイン） |
| コールバック URL | `https://cost.dev.swada-test-domain.com/auth/callback`、ローカル開発用 `http://localhost:5173/auth/callback` |
| トークン有効期限 | アクセストークン 1 時間、リフレッシュトークン 7 日 |
| 削除保護 | dev は無効（`deletion_protection = "INACTIVE"`）。destroy するとユーザーも消えるため、再構築後に招待し直す |

最初の管理者（自分）は、apply 後に CLI で作成して `admin` グループに入れる（07 の運用手順を参照）。ユーザー自体は Terraform で管理しない。

### app

| 項目 | 設定 |
|---|---|
| ECR | タグ上書き禁止（IMMUTABLE）、スキャン有効、古いイメージをライフサイクルで削除 |
| ECS タスク | 0.25 vCPU / 0.5 GB（dev）、ARM64（Graviton） |
| デプロイ | ローリング、サーキットブレーカー + 自動ロールバック |
| ECS Exec | 有効（踏み台の代わり） |
| タスク定義 | Terraform は初回作成のみ。イメージ更新は CI（`ignore_changes`） |
| ヘルスチェック | `/api/v1/health` |
| ログ | CloudWatch Logs（KMS 暗号化、dev 14 日 / prod 90 日） |

### batch

| タスク | 起動 | コマンド |
|---|---|---|
| ingest | EventBridge Scheduler（毎日 09:00 JST）、手動（API から RunTask） | `python -m app.jobs.ingest_costs` |
| migrate | CI のデプロイ時 | `alembic upgrade head` |

### edge

| 項目 | 設定 |
|---|---|
| オリジン | S3（OAC）、内部 ALB（VPC Origin） |
| ビヘイビア | `/api/*` はキャッシュなし・全ヘッダー転送、それ以外は S3 |
| SPA | 403/404 を `/index.html` に返す |
| WAF | AWS マネージドルール（Common、KnownBadInputs）、レートベースルール。パス単位の許可例外は作らない |
| 証明書 | ACM（us-east-1）。`cost.dev.swada-test-domain.com`。DNS 検証まで apply 内で完了（3.3 参照） |
| 代替ドメイン | `var.domain_name` |

## 7. IAM（最小権限）

| ロール | 主な権限 |
|---|---|
| API タスクロール | `bedrock:InvokeModel` / `InvokeModelWithResponseStream`（使用モデルと推論プロファイルのみ）、`ecs:RunTask`（ingest タスク定義のみ）、`iam:PassRole`（batch ロールのみ） |
| バッチタスクロール | `ce:GetCostAndUsage`、`ce:GetCostForecast`、（任意）`ce:GetAnomalies` |
| タスク実行ロール | ECR pull、Logs 書き込み、DB Secret の読み取り |
| Scheduler ロール | `ecs:RunTask`（ingest のみ）、`iam:PassRole`、RDS の停止・起動（dev） |
| GitHub Actions（plan） | 読み取り中心 + state バケットの読み取り |
| GitHub Actions（apply） | 本システムで使うサービスに限定。Environment（dev / prod）ごとにロールを分ける |
| GitHub Actions（deploy） | ECR push、`ecs:RegisterTaskDefinition`、`ecs:UpdateService`、`ecs:RunTask`、`iam:PassRole` |

OIDC の信頼ポリシーは `repo:<owner>/<repo>:environment:<env>` で絞る。apply は GitHub Environment `<env>-infra`、deploy は `<env>`、plan は `pull_request` からのみ引き受けられる。

ワークロード用ロール（ECS タスク、Scheduler など）は、名前を `aws-cost-analyzer-<env>-*` にし、パーミッションバウンダリ `aws-cost-analyzer-workload-boundary` を必ず付ける。apply ロールはこの条件を満たすロールしか作れない（bootstrap で強制）。詳細は `infra/bootstrap/README.md`。

OIDC プロバイダー（`arn:aws:iam::682236933002:oidc-provider/token.actions.githubusercontent.com`）はアカウントに 1 つしか作れず、service_03 で作成済みのため参照のみとする。ARN は直書きせず、次のように取得する。

```hcl
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}
```

## 8. コスト配分タグ

### 8.1 付けるタグ

provider の `default_tags` で全リソースに付ける。

```hcl
provider "aws" {
  region = "ap-northeast-1"
  default_tags {
    tags = {
      Project     = "aws-cost-analyzer"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
```

`aws.us_east_1` provider にも同じ `default_tags` を書く。

### 8.2 有効化（管理アカウント 042040773565 で実施）

このアカウントはメンバーアカウントのため、コスト配分タグを有効化できない（`Linked account doesn't have access to cost allocation tags` を確認済み）。

1. dev 環境を apply し、タグ付きのリソースを作る。
2. 最大 24 時間待つと、管理アカウントの「請求とコスト管理」→「コスト配分タグ」に `Project` と `Environment` が表示される。
3. 管理アカウントで有効化する。

   ```bash
   aws ce update-cost-allocation-tags-status --region us-east-1 \
     --cost-allocation-tags-status TagKey=Project,Status=Active TagKey=Environment,Status=Active
   ```

4. さらに最大 24 時間で Cost Explorer に反映される。有効化前の料金にはタグが付かない。過去分が必要なら、管理アカウントの「コスト配分タグ」画面からバックフィルを申請する。

### 8.3 アプリでの利用

有効化後は、メンバーアカウントのバッチから `GroupBy=[{Type: TAG, Key: Project}]` で集計できる。画面に「このサービス自体の料金」を表示する（任意機能 F-09 と合わせて表示）。

## 9. 手動で残す作業（初回のみ）

| 作業 | 状態 | 理由 |
|---|---|---|
| `infra/bootstrap` の apply | 未実施 | state 保存先とデプロイ用ロールを作るため（鶏と卵） |
| Cost Explorer の有効化 | 済み（API 呼び出しを確認） | アカウント単位の設定 |
| Bedrock の Anthropic 利用目的の申請 | 済み | 初回のみ必要 |
| コスト配分タグの有効化 | 未実施（dev 構築後） | 管理アカウントでのみ可能（8.2） |
| GitHub リポジトリの作成 | 未実施 | OIDC の信頼ポリシーにリポジトリ名を書くため |

## 10. コスト見積もり（概算・月額）

| 項目 | dev | prod |
|---|---|---|
| ALB | 約 $20 | 約 $20 |
| Fargate（API 1 タスク） | 約 $8（夜間停止で減） | 約 $15 |
| RDS | 約 $13（夜間停止で減） | 約 $27 |
| NAT Gateway | なし | 約 $45 |
| CloudFront / S3 / WAF | 約 $6 | 約 $6 |
| Bedrock / Cost Explorer API | 数ドル（利用量次第） | 同左 |
| 合計（目安） | 約 $35〜50 | 約 $110〜120 |

金額は概算。構築時に AWS Pricing Calculator で確認する。

### コスト削減策

- dev は EventBridge Scheduler で夜間・週末に RDS 停止、ECS の desiredCount を 0 にする（Lambda 不要）。
- 長期間使わないときは `terraform destroy`（dev は削除保護なし）。
- Fargate は ARM64 を使う。
- AWS Budgets で月額予算を設定し、80% / 100% で通知する。

## 11. 未決事項

| No | 内容 |
|---|---|
| 1 | 内部 ALB を CloudFront VPC Origin で使う構成の Terraform 対応状況を実装時に確認（`aws_cloudfront_vpc_origin`） |

## 12. 後回しにした事項（prod 構築時に決める）

MVP は dev 環境のみ構築する。`envs/prod/` は作らない。

| No | 内容 |
|---|---|
| 1 | prod のドメイン。`cost.swada-test-domain.com` にする場合は、親ゾーンのあるアカウントで NS 委任が 1 回必要 |
| 2 | prod の Multi-AZ を有効にするか |
