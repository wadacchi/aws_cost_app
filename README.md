# AI AWS Cost Analyzer

AWS の利用料金を取り込み、集計し、生成AI（Amazon Bedrock）で増加要因の分析と削減提案を行う Web サービス。

- バックエンド: FastAPI（Python）
- 実行基盤: ECS Fargate + RDS PostgreSQL
- IaC: Terraform
- CI/CD: GitHub Actions（OIDC）

## 設計方針

1. 画面表示のたびに Cost Explorer API を呼ばない。日次バッチで DB に取り込み、画面は DB から読む。
2. 生の料金データを AI に渡さない。前月比などは Python で集計し、集計結果だけを渡す。
3. `terraform apply` 1 回で環境が揃う。手動作業とリソース ID の直書きをしない。
4. 部品を増やさない。API は 1 コンテナ、バッチは ECS RunTask、キューや WebSocket は使わない。

## ドキュメント

| No | ドキュメント | 内容 |
|---|---|---|
| 00 | [前回の反省点](docs/00_前回の反省点.md) | service_01〜03 から得た反省点と今回の対策 |
| 01 | [要件定義書](docs/01_要件定義書.md) | 目的、スコープ、機能要件、非機能要件 |
| 02 | [システム構成](docs/02_システム構成.md) | 全体構成図、処理の流れ、技術スタック |
| 03 | [DB設計](docs/03_DB設計.md) | ER 図、テーブル定義 |
| 04 | [API設計](docs/04_API設計.md) | エンドポイント一覧、リクエスト・レスポンス |
| 05 | [AI連携設計](docs/05_AI連携設計.md) | 分析レポート、チャット（Tool Use）、モデル選定 |
| 06 | [インフラ設計（Terraform）](docs/06_インフラ設計_Terraform.md) | ネットワーク、モジュール構成、IAM、コスト |
| 07 | [CI/CD・運用設計](docs/07_CICD・運用設計.md) | ワークフロー、デプロイ、監視、運用手順 |
| 08 | [設計判断記録（ADR）](docs/08_設計判断記録.md) | 主要な技術選定とその理由 |

## 予定ディレクトリ構成

```
aws_cost_app/
├── backend/          # FastAPI（API とバッチで同じイメージ）
├── frontend/         # React + TypeScript + Vite
├── infra/            # Terraform（bootstrap / modules / envs）
├── docs/             # 設計書
├── docker-compose.yml
└── .github/workflows/
```
