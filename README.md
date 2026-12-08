# Quasar

## 名前の由来

クェーサーのようなデータ基盤を目指したい
- クェーサーの中心にはブラックホールがいるように、あらゆるデータが集まる場所にしたい
- クェーサーに吸い込まれる物質は渦を巻くときの摩擦でエネルギーを放出するように、あらゆるデータの組み合わせで価値を生みたい
- クェーサーが吸い込み切れなかった物質を宇宙ジェットとして噴出するように、抑えきれないデータという価値を放ちたい
- クェーサーが宇宙の測量のための灯台であるように、組織内のシングル・ソース・オブ・トゥルース（SSOT）でありたい

## 必要なツール

- Docker（`kind` のコンテナランタイム）
- `kind`
- `kubectl`
- `helm`
- `just`
- `psql`（PostgreSQL クライアント）
- `uv`（`duckdb-cli` の実行に使用）
- `curl`（`--aws-sigv4` オプション対応版）

## クイックスタート

### デモ環境の構築・ダミーデータ投入・クエリ確認

```bash
just up
```

これだけで以下が順番に自動実行されます。

1. `kind` クラスタの作成（未作成の場合）と Namespace の準備
2. NATS / SeaweedFS / RisingWave のデプロイとポートフォワード
3. Iceberg 環境（Table Bucket / Namespace）とパイプライン（Source / MV / Sink）の構築
4. NATS へのダミーデータ 5 件投入
5. DuckDB による Iceberg テーブルの自動クエリ結果表示

完了後もポートフォワードは維持されるため、そのまま手動クエリを実行できます。

### 環境の削除

クラスタとポートフォワードをまとめて削除します。

```bash
just down
```

ゼロから作り直したい場合は以下を実行します。

```bash
just down && just up
```

## 手動操作

コマンド一覧は `just` で確認できます。

### Iceberg テーブルをクエリする（DuckDB）

```bash
# デフォルト（10件）
just query

# 件数を指定する場合
just query 20
```

### ダミーデータを追加投入する（NATS）

```bash
# デフォルト（5件 / 1秒間隔）
just seed

# 件数と間隔（秒）を指定する場合
just seed 10 1
```

### RisingWave に直接接続する（psql）

```bash
just psql
```

## リポジトリ構成

```text
.
├── justfile                              # 環境構築・データ投入・クエリのタスク定義
├── README.md                             # プロジェクト概要・クイックスタート
├── charts/                               # Helm チャート用の環境設定 (dev)
│   ├── nats-values-dev.yaml              # NATS (JetStream 有効, 1 replica)
│   ├── nack-values-dev.yaml              # NACK (JetStream K8s CRD Controller)
│   ├── seaweedfs-values-dev.yaml         # SeaweedFS (S3: 8333 / Iceberg REST: 8181)
│   └── risingwave-values-dev.yaml        # RisingWave (State Store: S3, Metadata: PostgreSQL)
├── manifests/
│   └── nats.yaml                         # NATS Stream CRD (TEST_STREAM / tests.*)
├── scripts/
│   ├── setup_iceberg_environment.sh      # iceberg-bucket と demo_db Namespace の初期作成
│   └── publish_nats.sh                   # nats-box 経由でテスト用 JSON を送信
├── sql/
│   ├── create_source.sql                 # RisingWave Source (nats_tests_source) 定義
│   ├── create_mv_nats_tests.sql          # Materialized View (mv_nats_tests) 定義
│   ├── create_iceberg_sink.sql           # Iceberg Sink (nats_to_iceberg_sink) 定義
│   ├── query_mv_nats_tests.sql           # RisingWave 上の MV 確認用クエリ
│   └── query_iceberg.duckdb.sql          # DuckDB 用の Iceberg クエリテンプレート
└── docs/                                 # ドキュメント類
    ├── architecture.md                   # アーキテクチャ図・コンポーネント・接続情報
    ├── data-catalog.md                   # データカタログ・テーブル定義書
    └── user-guide.md                     # 利用者向け データ参照・投入ガイド
```

## ドキュメント

- [アーキテクチャ構成図](docs/architecture.md)
- [データカタログ / テーブル定義書](docs/data_catalog.md)
- [データ参照・投入ガイド](docs/user_guide.md)
