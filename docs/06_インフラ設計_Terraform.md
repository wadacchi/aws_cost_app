# 06. インフラ設計（Terraform）

## 1. 方針

- `terraform apply` 1 回で 1 環境が揃う。ARN のコピーや事前の手動作成をしない。
- リソース ID は直書きしない。モジュールの出力を参照で受け渡す。
- dev は NAT を置かず固定費を抑える。prod は Private Subnet + NAT。
- 他サービスとリソース（VPC、RDS、Secret）を共有しない。

## 2. ネットワーク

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

Interface 型 VPC Endpoint は、必要数（ECR api/dkr、Logs、Secrets Manager、Bedrock Runtime、ECS 関連）を考えると NAT より高くなるため MVP では使わない。Cost Explorer の VPC Endpoint の有無は構築時に確認する。

### セキュリティグループ

| SG | 受信 | 送信 |
|---|---|---|
| alb | CloudFront の VPC Origin 用 SG / マネージドプレフィックスリストから 443 | ecs-api へ 8000 |
| ecs-api | alb から 8000 | 443（AWS API）、rds へ 5432 |
| ecs-batch | なし | 443（AWS API）、rds へ 5432 |
| rds | ecs-api、ecs-batch から 5432 | なし |

SSH（22）はどこにも開けない。

## 3. ディレクトリ構成

```
infra/
├── bootstrap/                 # 最初に 1 回だけローカルで apply（state はローカル）
│   ├── main.tf                # state 用 S3、GitHub OIDC プロバイダー、デプロイ用 IAM ロール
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

## 4. 主要リソース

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
| 証明書 | ACM（us-east-1）。Route 53 があれば DNS 検証まで自動化 |

## 5. IAM（最小権限）

| ロール | 主な権限 |
|---|---|
| API タスクロール | `bedrock:InvokeModel` / `InvokeModelWithResponseStream`（使用モデルと推論プロファイルのみ）、`ecs:RunTask`（ingest タスク定義のみ）、`iam:PassRole`（batch ロールのみ） |
| バッチタスクロール | `ce:GetCostAndUsage`、`ce:GetCostForecast`、（任意）`ce:GetAnomalies` |
| タスク実行ロール | ECR pull、Logs 書き込み、DB Secret の読み取り |
| Scheduler ロール | `ecs:RunTask`（ingest のみ）、`iam:PassRole`、RDS の停止・起動（dev） |
| GitHub Actions（plan） | 読み取り中心 + state バケットの読み取り |
| GitHub Actions（apply） | 本システムで使うサービスに限定。Environment（dev / prod）ごとにロールを分ける |
| GitHub Actions（deploy） | ECR push、`ecs:RegisterTaskDefinition`、`ecs:UpdateService`、`ecs:RunTask`、`iam:PassRole` |

OIDC の信頼ポリシーは `repo:<owner>/<repo>:environment:<env>` で絞る。

## 6. 手動で残す作業（初回のみ）

| 作業 | 理由 |
|---|---|
| `infra/bootstrap` の apply | state 保存先と OIDC を作るため（鶏と卵） |
| Cost Explorer の有効化 | アカウント単位の設定 |
| Bedrock のモデルアクセス有効化 | コンソールでの同意が必要 |
| ドメインの取得 | 契約が必要 |

## 7. コスト見積もり（概算・月額）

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

## 8. 未決事項

| No | 内容 |
|---|---|
| 1 | ドメインを Route 53 で管理しているか。dev もカスタムドメインにするか（しない場合は CloudFront のデフォルトドメインを使用） |
| 2 | prod の Multi-AZ を有効にするか |
| 3 | 内部 ALB を CloudFront VPC Origin で使う構成の Terraform 対応状況を実装時に確認（`aws_cloudfront_vpc_origin`） |
