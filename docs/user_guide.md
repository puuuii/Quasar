# データ参照・投入ガイド

このガイドでは、環境起動後（`just up` 完了後）にデータを参照・投入する手順を説明します。

## 1. データを参照する（DuckDB）

### 基本的な確認（just コマンド）

`just query` を実行すると、自動的にポートフォワード（`8181`, `8333`）を張った上で DuckDB から `demo_db.demo_table` を検索します。

```bash
# 最新・先頭から 10 件を表示（デフォルト）
just query

# 件数を指定して表示（例: 50 件）
just query 50
```

### 任意の SQL で集計・絞り込みをする

`sql/query_iceberg.duckdb.sql` をベースに、DuckDB の対話シェルやワンライナーで自由な集計が可能です。`just query` を一度実行済みであればポートフォワードが開いているため、以下のようにパイプで SQL を渡せます。

```bash
# 例: 件数カウントや最新日時の確認
uv tool run --from duckdb-cli duckdb -c "
INSTALL httpfs; INSTALL iceberg; LOAD httpfs; LOAD iceberg;
CREATE OR REPLACE SECRET seaweedfs_secret (
    TYPE s3, PROVIDER config,
    KEY_ID 'seaweedfs_rw_access', SECRET 'seaweedfs_rw_secret',
    REGION 'us-east-1', ENDPOINT '127.0.0.1:8333',
    URL_STYLE 'path', USE_SSL false
);
ATTACH 'iceberg-bucket' AS iceberg_catalog (
    TYPE iceberg, URI 'http://127.0.0.1:8181',
    AUTHORIZATION_TYPE 'sigv4', SIGV4_SERVICE 's3', SIGV4_REGION 'us-east-1',
    SECRET seaweedfs_secret, ACCESS_DELEGATION_MODE 'none'
);
SELECT COUNT(*) AS total_rows, MIN(created_at) AS min_ts, MAX(created_at) AS max_ts
FROM iceberg_catalog.demo_db.demo_table;
"
```

### RisingWave 上の中間データを確認する（任意）

Iceberg へ書き出される前のデータ（`mv_nats_tests`）を直接確認したい場合は、`just psql` で RisingWave に接続できます。

```bash
just psql
```

接続後の SQL 例：

```sql
SELECT * FROM mv_nats_tests ORDER BY id DESC LIMIT 10;
```

## 2. テストデータを投入する（NATS）

### 基本的な投入（just コマンド）

`just seed` を使うと、NATS の `tests.demo` サブジェクトへテスト用 JSON メッセージを送信できます。

```bash
# デフォルト（5件を 1秒間隔で送信）
just seed

# 20件を 0.5秒間隔で送信する場合
just seed 20 0.5
```

> **補足**: `just seed` 実行後、Iceberg テーブル（`just query`）に反映されるまで数秒〜十数秒かかることがあります。

### メッセージ内容や送信回数を細かく指定する

`scripts/publish_nats.sh` を直接呼び出すと、環境変数で内容をカスタマイズできます。

| 環境変数 | デフォルト値 | 説明 |
| :--- | :--- | :--- |
| `NATS_SUBJECT` | `tests.demo` | 送信先サブジェクト（`tests.*` に一致させること） |
| `COUNT` | `0`（無限ループ） | 送信件数。`0` の場合は `Ctrl+C` で止めるまで送信し続けます |
| `PUBLISH_INTERVAL_SECONDS` | `5` | 送信間隔（秒） |
| `START_ID` / `MESSAGE_ID` | `1` | 開始 ID |
| `MESSAGE_PREFIX` / `MESSAGE_BODY` | `Hello RisingWave!` | メッセージ本文のプレフィックス |
| `APPEND_COUNTER` | `true` | `true` の場合、末尾に `Message #<番号>` を付与 |
| `CREATED_AT` | 現在時刻 | 固定の日時文字列を指定したい場合に設定 |

**実行例：固定メッセージを指定して 3 件だけ送信する**

```bash
COUNT=3 \
PUBLISH_INTERVAL_SECONDS=1 \
START_ID=100 \
MESSAGE_PREFIX="Custom Event" \
bash ./scripts/publish_nats.sh
```
