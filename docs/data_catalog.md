# データカタログ / テーブル定義書

Quasar で取り込まれるデータのスキーマと、各レイヤーでのオブジェクト定義をまとめています。

## 1. 分析用テーブル（Iceberg）

通常のデータ参照（DuckDB 等）では、このテーブルを参照します。

- **カタログ / Table Bucket**: `iceberg-bucket`
- **Namespace（データベース）**: `demo_db`
- **テーブル名**: `demo_table`
- **参照パス（DuckDB）**: `iceberg_catalog.demo_db.demo_table`
- **書き込み方式**: `append-only`（追記専用・更新/削除なし）
- **更新タイミング**: NATS へのデータ投入後、RisingWave のチェックポイント周期に応じて数秒〜十数秒程度で反映

### カラム定義

| カラム名 | データ型（SQL） | NULL 許容 | 説明 | サンプル値 |
| :--- | :--- | :--- | :--- | :--- |
| `id` | `INT` | 可 | メッセージの連番 ID | `1` |
| `message` | `VARCHAR` | 可 | メッセージ本文 | `Hello RisingWave! Message #1` |
| `created_at` | `TIMESTAMP` | 可 | 送信元で付与された作成日時 | `2026-12-08 07:30:00` |

## 2. ストリーム処理オブジェクト（RisingWave）

デバッグやリアルタイム状態確認のために `just psql` で参照できるオブジェクトです。

### `nats_tests_source`（Source）

NATS JetStream から直接メッセージを読み取る入口です。

- **接続先**: `nats://nats.quasar.svc.cluster.local:4222`
- **対象 Stream / Subject**: `TEST_STREAM` / `tests.*`
- **フォーマット**: `PLAIN` / `JSON`
- **Durable Consumer 名**: `risingwave_quasar_consumer`

### `mv_nats_tests`（Materialized View）

`nats_tests_source` の全カラムをそのまま保持するマテリアライズドビューです。

- **定義**: `SELECT * FROM nats_tests_source`
- **役割**: 複数のジョブから同じ NATS Source を直接参照すると NATS 側の durable consumer が分裂してメッセージ取りこぼしが起きるため、一度 MV で受けてから Sink へ渡しています。

### `nats_to_iceberg_sink`（Sink）

`mv_nats_tests` の変更を Iceberg テーブル（`demo_db.demo_table`）へ書き出す出口です。

- **コネクタ**: `iceberg`（`type = 'append-only'`, `force_append_only = 'true'`）
- **テーブル自動作成**: 有効（`create_table_if_not_exists = 'true'`）

## 3. 入力メッセージ形式（NATS）

NATS の `tests.*`（デフォルト `tests.demo`）へ投入する JSON ペイロードの仕様です。

```json
{
  "id": 1,
  "message": "Hello RisingWave! Message #1",
  "created_at": "2026-12-08 07:30:00"
}
```
