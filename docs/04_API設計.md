# 04. API設計

- ベースパス: `/api/v1`
- 認証: `Authorization: Bearer <Cognito アクセストークン>`（`/health` を除く）
  - API は JWKS で署名を検証し、`iss`（User Pool）、`client_id`、`token_use = access`、有効期限を確認する。
  - 権限は `cognito:groups` で判定する。`admin` グループなら admin、それ以外は viewer。
- 形式: JSON（チャットの回答のみ SSE）
- 仕様書: FastAPI が生成する OpenAPI（`/api/docs`）。prod では無効化するか管理者のみに制限する。

## 1. エンドポイント一覧

| メソッド | パス | 権限 | 内容 |
|---|---|---|---|
| GET | `/health` | なし | ALB / CloudFront 用ヘルスチェック |
| GET | `/me` | viewer | ログインユーザー情報 |
| GET | `/costs/summary?month=YYYY-MM` | viewer | 当月合計、前月同期比、月末予測 |
| GET | `/costs/daily?from=&to=&service=` | viewer | 日別推移 |
| GET | `/costs/services?month=YYYY-MM` | viewer | サービス別内訳、増加額ランキング |
| GET | `/ingest/jobs` | admin | 取り込み履歴 |
| POST | `/ingest/jobs` | admin | 手動取り込み（RunTask を起動） |
| POST | `/analyses` | viewer | AI 分析レポート作成 |
| GET | `/analyses` | viewer | レポート一覧 |
| GET | `/analyses/{id}` | viewer | レポート詳細 |
| POST | `/chat/sessions` | viewer | チャット開始 |
| GET | `/chat/sessions/{id}/messages` | viewer | チャット履歴 |
| POST | `/chat/sessions/{id}/messages` | viewer | 質問送信（SSE で回答） |

`POST /ingest/jobs` は API タスクから `ecs:RunTask` を呼ぶ。API タスク自身は Cost Explorer の権限を持たない。

## 2. 主要 API の例

### GET /costs/summary?month=2026-12

```json
{
  "month": "2026-12",
  "currency": "USD",
  "total": 52.31,
  "previous_month_same_period": 44.10,
  "diff": 8.21,
  "diff_rate": 0.186,
  "forecast": { "amount": 98.40, "lower": 90.12, "upper": 106.70 },
  "is_estimated": true,
  "last_ingested_at": "2026-12-10T00:05:12Z"
}
```

前月比は「前月の同じ日数分」と比較する（月の途中で前月の全額と比べない）。

### GET /costs/services?month=2026-12

```json
{
  "month": "2026-12",
  "items": [
    { "service": "Amazon Virtual Private Cloud", "amount": 15.20, "previous": 3.10, "diff": 12.10 },
    { "service": "Amazon Relational Database Service", "amount": 10.05, "previous": 9.80, "diff": 0.25 }
  ]
}
```

### POST /analyses

リクエスト:

```json
{ "month": "2026-12", "force": false }
```

レスポンス（201、キャッシュ時は 200）:

```json
{
  "id": "6b1f...",
  "month": "2026-12",
  "cached": false,
  "result": {
    "summary": "今月は前月同期比 +18.6% ...",
    "drivers": [
      { "service": "Amazon Virtual Private Cloud", "diff": 12.10, "reason": "NAT Gateway の処理データ量が増加" }
    ],
    "recommendations": [
      { "title": "S3 Gateway Endpoint の導入", "estimated_saving": 8.0, "priority": "high", "detail": "..." }
    ]
  },
  "usage": { "model_id": "...", "input_tokens": 2100, "output_tokens": 640 }
}
```

### POST /chat/sessions/{id}/messages

リクエスト:

```json
{ "content": "先月から一番増えたサービスは？" }
```

レスポンス（`text/event-stream`）:

```
event: tool
data: {"name": "get_service_breakdown", "args": {"month": "2026-12"}}

event: delta
data: {"text": "一番増えたのは"}

event: delta
data: {"text": " Amazon VPC（+12.10 USD）です。"}

event: done
data: {"message_id": 123, "input_tokens": 1800, "output_tokens": 210}
```

## 3. エラー形式

```json
{ "error": { "code": "RATE_LIMITED", "message": "本日の AI 利用回数の上限に達しました" } }
```

| HTTP | code | 例 |
|---|---|---|
| 400 | `VALIDATION_ERROR` | month の形式不正 |
| 401 | `UNAUTHORIZED` | JWT なし・期限切れ |
| 403 | `FORBIDDEN` | viewer が admin API を呼んだ |
| 404 | `NOT_FOUND` | レポートが存在しない |
| 409 | `INGEST_RUNNING` | 取り込みが実行中 |
| 429 | `RATE_LIMITED` | AI 利用回数の上限 |
| 502 | `AI_UPSTREAM_ERROR` | Bedrock のエラー、回答 JSON の検証失敗 |

## 4. 制限

| 対象 | 上限（初期値） |
|---|---|
| AI 分析レポート作成 | 1 ユーザー 1 日 10 回 |
| チャット送信 | 1 ユーザー 1 日 50 回 |
| チャット 1 回のツール呼び出し | 5 回まで |

上限は環境変数で変更できるようにする。WAF のレートベースルールでも IP 単位の上限をかける。
