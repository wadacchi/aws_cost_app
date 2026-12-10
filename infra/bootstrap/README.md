# infra/bootstrap

Terraform の state 保存先と、GitHub Actions が使う IAM ロールを作る。最初に 1 回だけ、管理者権限でローカルから apply する。

## 作るもの

| リソース | 名前 | 用途 |
|---|---|---|
| S3 バケット | `aws-cost-analyzer-tfstate-<アカウントID>` | 全環境の state。`use_lockfile` でロック（DynamoDB 不要） |
| IAM ポリシー | `aws-cost-analyzer-workload-boundary` | ワークロード用ロールに必須のパーミッションバウンダリ |
| IAM ロール | `aws-cost-analyzer-gha-plan` | PR での `terraform plan`（ReadOnlyAccess） |
| IAM ロール | `aws-cost-analyzer-gha-apply-<env>` | `terraform apply`（GitHub Environment `<env>-infra`） |
| IAM ロール | `aws-cost-analyzer-gha-deploy-<env>` | アプリのデプロイ（GitHub Environment `<env>`） |

GitHub の OIDC プロバイダーはアカウントに作成済みのため、`data` で参照する。

## 権限の考え方

- apply ロールが作れる IAM ロールは `aws-cost-analyzer-<env>-*` のみで、`workload-boundary` の付与が必須。apply ロールが自分より強いロールを作って権限昇格することを防ぐ。
- apply ロールは bootstrap が作ったロール・バウンダリ・OIDC プロバイダーを変更できない。
- apply ロールは自分の環境の state（`<env>/`）しか書き込めない。
- deploy ロールは ECR への push、タスク定義の登録、サービス更新、RunTask、フロントエンドの S3 同期と CloudFront の invalidation のみ。

## 手順

```bash
cd infra/bootstrap
aws sso login --profile swada-dev-admin

cp terraform.tfvars.example terraform.tfvars   # github_owner / github_repo を確認
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

### state を S3 に移す（apply 後）

bootstrap 自身の state はローカルにできる。失わないように、作成したバケットへ移す。

バケット名は `backend.tf` を作る**前に**取得する。`backend.tf` を作った後は backend が未初期化になり、`terraform output` が失敗する。

```bash
BUCKET=$(terraform output -raw state_bucket)   # aws-cost-analyzer-tfstate-<アカウントID>

cat > backend.tf <<'EOF'
terraform {
  backend "s3" {
    key          = "bootstrap/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }
}
EOF

terraform init -migrate-state \
  -backend-config="bucket=${BUCKET}" \
  -backend-config="profile=swada-dev-admin"

terraform plan   # No changes になることを確認
```

移行後はローカルの `terraform.tfstate`、`terraform.tfstate.backup`、`tfplan` を削除してよい。

### 移行済みの環境で作業するとき（別の PC、作業ディレクトリの再作成など）

`backend.tf` はリポジトリに含まれているため、初期化するだけでよい。

```bash
terraform init \
  -backend-config="bucket=aws-cost-analyzer-tfstate-682236933002" \
  -backend-config="profile=swada-dev-admin"
```

### GitHub の設定

`terraform output` の値を GitHub に登録する。

| 場所 | 名前 | 値 |
|---|---|---|
| Repository variables | `AWS_PLAN_ROLE_ARN` | `github_plan_role_arn` |
| Environment `dev-infra` の variables | `AWS_ROLE_ARN` | `github_apply_role_arns["dev"]` |
| Environment `dev` の variables | `AWS_ROLE_ARN` | `github_deploy_role_arns["dev"]` |

`dev-infra` には「Required reviewers」を設定し、apply 前に承認を必須にする。

## 環境を追加するとき

`terraform.tfvars` の `environments` に追加して apply する。

```hcl
environments = {
  dev  = { hosted_zone_name = "dev.swada-test-domain.com" }
  prod = { hosted_zone_name = "<prod のホストゾーン>" }
}
```
