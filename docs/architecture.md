# アーキテクチャ構成図

Quasar（dev 環境）は、`kind` 上の単一 Kubernetes Namespace（`quasar`）に構築されたストリーミング・レイクハウス基盤です。NATS で受信したイベントを RisingWave でリアルタイム処理し、SeaweedFS 上の Apache Iceberg テーブルへ保存して DuckDB から参照します。

## 全体構成図

```mermaid
flowchart LR
    subgraph PC["ローカル環境 (just / CLI)"]
        direction TB
        Pub["1. テストデータ送信\n(publish_nats.sh)"]
        Psql["SQL定義・デバッグ\n(psql -> localhost:4567)"]
        DuckDB["5. データ検索・分析\n(DuckDB CLI)"]
    end

    subgraph K8s["kind クラスタ: quasar / Namespace: quasar"]
        direction LR

        subgraph Queue["2. メッセージング層 (NATS / JetStream)"]
            direction TB
            NatsBox["テスト送信踏み台\n(nats-box Pod)"]
            NATS["メッセージキュー\n(nats StatefulSet)\nポート: 4222\nStream: TEST_STREAM / tests.*"]
            NACK["Stream設定管理係\n(nack Deployment)"]
            NACK -. "CRD (quasar-stream) から自動作成" .-> NATS
            NatsBox -- "JSON送信 (:4222)" --> NATS
        end

        subgraph Process["3. ストリーム処理層 (RisingWave)"]
            direction TB
            RW["ストリーム処理エンジン\n(risingwave Service: 4567)\nSource -> MV -> Sink"]
            PG[("メタデータDB\n(PostgreSQL)")]
            RW <--> PG
        end

        subgraph Storage["4. ストレージ / カタログ層 (SeaweedFS)"]
            direction TB
            SFS_S3["S3 & Iceberg REST 窓口\n(seaweedfs-s3)\nS3 API: 8333 / Iceberg REST: 8181\nKey: seaweedfs_rw_access"]
            SFS_Core["管理・ファイル保存本体\n(master: 9333 / filer / volume)"]
            Bucket_RW[("risingwave-bucket\n通常S3バケット\n(RisingWave 作業領域)")]
            Bucket_Iceberg[("iceberg-bucket\nTable Bucket\n(demo_db.demo_table)")]

            SFS_S3 --> SFS_Core
            SFS_Core --- Bucket_RW
            SFS_Core --- Bucket_Iceberg
        end
    end

    Pub -- "kubectl exec" --> NatsBox
    Psql -- "port-forward (:4567)" --> RW
    NATS -- "データ取得 (:4222)\ndurable: risingwave_quasar_consumer" --> RW
    RW -- "① 内部状態の保存 (State Store)\nS3: 8333 -> risingwave-bucket" --> SFS_S3
    RW -- "② Icebergテーブル出力\n目次: REST 8181 / 本体(Parquet): S3 8333\n-> iceberg-bucket" --> SFS_S3
    DuckDB -- "port-forward\n(REST: 8181 / S3: 8333)" --> SFS_S3
```

### RisingWave と SeaweedFS の通信が 2 系統ある理由

同じ `seaweedfs-s3` に対して通信していますが、**RisingWave 自身の作業用**と**分析用の出力先**で役割とバケットが分かれています。

1. **内部状態の保存（State Store / `8333` → `risingwave-bucket`）**: RisingWave 自身が処理途中の状態や MV のデータを永続化するための作業領域です（利用者が直接参照するデータではありません）。
2. **Iceberg テーブル出力（REST `8181` + S3 `8333` → `iceberg-bucket`）**: Sink（`nats_to_iceberg_sink`）が分析用テーブル `demo_db.demo_table` を書き出す通信です。S3（`8333`）に Parquet ファイル本体を書き込み、Iceberg REST Catalog（`8181`）にテーブルの目次（最新スナップショット）を登録します。

## 接続情報・シークレット・バケット一覧（dev 環境）

### ポート・エンドポイント

| コンポーネント | クラスタ内 Service / エンドポイント | ローカル接続（port-forward） | 用途 |
| :--- | :--- | :--- | :--- |
| **NATS** | `nats.quasar.svc.cluster.local:4222` | — | メッセージ送受信（JetStream） |
| **RisingWave** | `risingwave.quasar.svc.cluster.local:4567` | `localhost:4567` | `psql` 接続（DB: `dev`, User: `root`） |
| **SeaweedFS (Iceberg REST)** | `http://seaweedfs-s3.quasar.svc.cluster.local:8181` | `http://127.0.0.1:8181` | Iceberg REST Catalog API |
| **SeaweedFS (S3 API)** | `http://seaweedfs-s3.quasar.svc.cluster.local:8333` | `127.0.0.1:8333` | S3 互換オブジェクトストレージ |
| **SeaweedFS (Master)** | `localhost:9333`（Pod 内） | — | `weed shell` による管理操作 |

### 認証情報（dev 用固定値）

> 本番環境では必ずシークレット管理機構（Kubernetes Secret 等）へ切り替えてください。

| 対象 | 項目 | 値 |
| :--- | :--- | :--- |
| **SeaweedFS S3 / Iceberg REST** | Access Key (`KEY_ID`) | `seaweedfs_rw_access` |
| **SeaweedFS S3 / Iceberg REST** | Secret Key (`SECRET`) | `seaweedfs_rw_secret` |
| **SeaweedFS S3 / Iceberg REST** | Region / SigV4 Service | `us-east-1` / `s3` |
| **RisingWave (`psql`)** | Database / User | `dev` / `root`（パスワードなし） |

### バケット・論理リソース

| 名称 | 種別 | 作成方法 | 用途 |
| :--- | :--- | :--- | :--- |
| `risingwave-bucket` | 通常 S3 バケット | Helm (`seaweedfs-values-dev.yaml`) | RisingWave の State Store（チェックポイント等） |
| `iceberg-bucket` | SeaweedFS Table Bucket | `setup_iceberg_environment.sh` (`weed shell`) | Iceberg テーブル本体・メタデータの保存先 |
| `demo_db` | Iceberg Namespace | `setup_iceberg_environment.sh` (REST API) | Iceberg テーブルの論理データベース |
| `demo_table` | Iceberg Table | `create_iceberg_sink.sql` (自動作成) | 最終的な分析対象テーブル（`demo_db.demo_table`） |
| `TEST_STREAM` | NATS JetStream | `manifests/nats.yaml` (NACK CRD) | `tests.*` サブジェクトのメッセージ永続化（file） |
