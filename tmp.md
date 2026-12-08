```nats-values-dev.yaml
config:
  jetstream:
    enabled: true
    # dev環境なのでファイル永続化のストレージサイズ等を小さめに制限可能
    maxMemory: 1Gi
    maxStore: 10Gi

cluster:
  enabled: false # devなのでクラスタリングは無効

replicas: 1 # devなので1レプリカ

k8sControlLoop:
  enabled: true
```
```nack-values-dev.yaml
jetstream:
  # NATSのService URLを指定（同じNamespace内なので短縮可能）
  nats:
    url: "nats://nats.quasar.svc.cluster.local:4222"
  crd:
    enabled: true
```
```risingwave-values-dev.yaml
stateStore:
  type: s3
  s3:
    enabled: true
    bucket: "risingwave-bucket"
    endpoint: "http://seaweedfs-s3.quasar.svc.cluster.local:8333"
    region: "us-east-1"
    authentication:
      useServiceAccount: false
      accessKey: "seaweedfs_rw_access"
      secretAccessKey: "seaweedfs_rw_secret"
    forcePathStyle: true

minio:
  enabled: false

tags:
  minio: false
  postgresql: true
```
```seaweedfs-values-dev.yaml
master:
  replicas: 1
volume:
  replicas: 1
filer:
  replicas: 1

s3:
  enabled: true
  enableAuth: true
  # SeaweedFS組み込みのIceberg REST Catalogを有効化（Service seaweedfs-s3 から8181で公開）
  icebergPort: 8181
  credentials:
    admin:
      accessKey: "seaweedfs_rw_access"
      secretKey: "seaweedfs_rw_secret"
  # 通常バケットのみ。Iceberg用のテーブルバケット(iceberg-bucket)は setup_iceberg_environment.sh で作成する
  createBuckets:
    - name: "risingwave-bucket"
```
```nats.yaml
apiVersion: jetstream.nats.io/v1beta2
kind: Stream
metadata:
  name: quasar-stream
  namespace: quasar
spec:
  name: TEST_STREAM
  subjects:
    - "tests.*"
  storage: file # JetStreamのデータ永続化
  replicas: 1
  retention: limits
```
```setup_iceberg_environment.sh
#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-quasar}"
CATALOG_URL="${CATALOG_URL:-http://localhost:8181}"
TABLE_BUCKET="${TABLE_BUCKET:-iceberg-bucket}"
ICEBERG_NAMESPACE="${ICEBERG_NAMESPACE:-demo_db}"
S3_REGION="${S3_REGION:-us-east-1}"
S3_ACCESS_KEY="${S3_ACCESS_KEY:-seaweedfs_rw_access}"
S3_SECRET_KEY="${S3_SECRET_KEY:-seaweedfs_rw_secret}"

echo "=== 1. Creating Table Bucket '$TABLE_BUCKET' in SeaweedFS ==="
MASTER_POD=$(kubectl get pods -n "$NAMESPACE" \
  -l app.kubernetes.io/name=seaweedfs,app.kubernetes.io/component=master \
  -o jsonpath='{.items[0].metadata.name}')

run_weed_shell() {
  echo "$1" | kubectl exec -i -n "$NAMESPACE" "$MASTER_POD" -- weed shell -master=localhost:9333
}

EXISTING_BUCKETS=$(run_weed_shell "s3tables.bucket -list" 2>&1 || true)
if grep -qw -- "$TABLE_BUCKET" <<<"$EXISTING_BUCKETS"; then
  echo "Table Bucket '$TABLE_BUCKET' already exists."
else
  run_weed_shell "s3tables.bucket -create -name $TABLE_BUCKET -account 000000000000"
  echo "Table Bucket '$TABLE_BUCKET' created."
fi
echo ""

echo "=== 2. Creating Namespace '$ICEBERG_NAMESPACE' via Iceberg REST Catalog ==="
RESP_FILE=$(mktemp)
trap 'rm -f "$RESP_FILE"' EXIT

STATUS="000"
for attempt in 1 2 3 4 5; do
  STATUS=$(curl -s -o "$RESP_FILE" -w "%{http_code}" -X POST "$CATALOG_URL/v1/$TABLE_BUCKET/namespaces" \
    --aws-sigv4 "aws:amz:$S3_REGION:s3" \
    --user "$S3_ACCESS_KEY:$S3_SECRET_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"namespace\": [\"$ICEBERG_NAMESPACE\"]}" || true)
  [ "$STATUS" != "000" ] && break
  echo "Catalog not reachable yet (attempt $attempt/5), retrying..."
  sleep 3
done

case "$STATUS" in
  200|201)
    echo "Namespace '$ICEBERG_NAMESPACE' created successfully."
    ;;
  409)
    echo "Namespace '$ICEBERG_NAMESPACE' already exists."
    ;;
  *)
    echo "Failed to create namespace (Status: $STATUS):"
    cat "$RESP_FILE"
    echo ""
    exit 1
    ;;
esac
echo ""
```
```publish_nats.sh
#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-quasar}"
NATS_SUBJECT="${NATS_SUBJECT:-tests.demo}"
PUBLISH_INTERVAL_SECONDS="${PUBLISH_INTERVAL_SECONDS:-5}"
MESSAGE_PREFIX="${MESSAGE_BODY:-${MESSAGE_PREFIX:-Hello RisingWave!}}"
START_ID="${MESSAGE_ID:-${START_ID:-1}}"
CREATED_AT="${CREATED_AT:-}"
COUNT="${COUNT:-0}"
APPEND_COUNTER="${APPEND_COUNTER:-true}"

echo "Retrieving NATS_BOX_POD..."
NATS_BOX_POD=$(kubectl get pods -n "$NAMESPACE" -l app.kubernetes.io/component=nats-box -o jsonpath='{.items[0].metadata.name}')
if [[ -z "$NATS_BOX_POD" ]]; then
  echo "Error: nats-box pod not found in namespace '$NAMESPACE'." >&2
  exit 1
fi

build_payload() {
  local id="$1"
  local message="$2"
  local created_at="$3"

  if command -v jq >/dev/null 2>&1; then
    jq -nc \
      --argjson id "$id" \
      --arg message "$message" \
      --arg created_at "$created_at" \
      '{id: $id, message: $message, created_at: $created_at}'
  else
    python3 -c 'import json, sys; print(json.dumps({"id": int(sys.argv[1]), "message": sys.argv[2], "created_at": sys.argv[3]}))' \
      "$id" "$message" "$created_at"
  fi
}

echo "NATS Box Pod: $NATS_BOX_POD"
if [[ "$COUNT" -eq 0 ]]; then
  echo "Starting to publish messages every $PUBLISH_INTERVAL_SECONDS seconds. Press Ctrl+C to stop."
fi

counter="$START_ID"
published=0
while [[ "$COUNT" -eq 0 || "$published" -lt "$COUNT" ]]; do
  timestamp="${CREATED_AT:-$(date "+%Y-%m-%d %H:%M:%S")}"
  if [[ "$APPEND_COUNTER" == "true" ]]; then
    message="$MESSAGE_PREFIX Message #$counter"
  else
    message="$MESSAGE_PREFIX"
  fi

  payload=$(build_payload "$counter" "$message" "$timestamp")
  echo "Publishing: $payload"
  kubectl exec -i "$NATS_BOX_POD" -n "$NAMESPACE" -- nats pub "$NATS_SUBJECT" "$payload"

  counter=$((counter + 1))
  published=$((published + 1))
  if [[ "$COUNT" -eq 0 || "$published" -lt "$COUNT" ]]; then
    sleep "$PUBLISH_INTERVAL_SECONDS"
  fi
done
```
```create_source.sql
DROP SOURCE IF EXISTS nats_tests_source CASCADE;

CREATE SOURCE nats_tests_source (
    id INT,
    message VARCHAR,
    created_at TIMESTAMP
)
WITH (
    connector = 'nats',
    server_url = 'nats://nats.quasar.svc.cluster.local:4222',
    subject = 'tests.*',
    stream = 'TEST_STREAM',
    connect_mode = 'plain',
    consumer.durable_name = 'risingwave_quasar_consumer'
)
FORMAT PLAIN ENCODE JSON;
```
```query_mv_nats_tests.sql
SELECT *
FROM mv_nats_tests
LIMIT 10;
```
```query_iceberg.duckdb.sql
INSTALL httpfs;
INSTALL iceberg;
LOAD httpfs;
LOAD iceberg;

CREATE OR REPLACE SECRET seaweedfs_secret (
    TYPE s3,
    PROVIDER config,
    KEY_ID '__S3_ACCESS_KEY__',
    SECRET '__S3_SECRET_KEY__',
    REGION '__S3_REGION__',
    ENDPOINT '__S3_ENDPOINT__',
    URL_STYLE 'path',
    USE_SSL false
);

ATTACH '__TABLE_BUCKET__' AS iceberg_catalog (
    TYPE iceberg,
    URI '__CATALOG_URL__',
    AUTHORIZATION_TYPE 'sigv4',
    SIGV4_SERVICE 's3',
    SIGV4_REGION '__S3_REGION__',
    SECRET seaweedfs_secret,
    ACCESS_DELEGATION_MODE 'none'
);

SELECT *
FROM iceberg_catalog.__ICEBERG_NAMESPACE__.__ICEBERG_TABLE__
LIMIT __QUERY_LIMIT__;
```
```create_mv_nats_tests.sql
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_nats_tests AS
SELECT *
FROM nats_tests_source;
```
```create_iceberg_sink.sql
DROP SINK IF EXISTS nats_to_iceberg_sink;

-- MV経由で消費する: 同一ソースを複数ジョブが直接参照するとNATS consumer(durable)が複数に分裂し、メッセージが片方にだけ届くため
CREATE SINK IF NOT EXISTS nats_to_iceberg_sink
FROM mv_nats_tests
WITH (
    connector = 'iceberg',
    type = 'append-only',
    force_append_only = 'true',
    catalog.type = 'rest',
    catalog.name = 'default',
    catalog.uri = 'http://seaweedfs-s3.quasar.svc.cluster.local:8181',
    catalog.rest.sigv4_enabled = 'true',
    catalog.rest.signing_region = 'us-east-1',
    catalog.rest.signing_name = 's3',
    warehouse.path = 's3://iceberg-bucket',
    s3.endpoint = 'http://seaweedfs-s3.quasar.svc.cluster.local:8333',
    s3.region = 'us-east-1',
    s3.access.key = 'seaweedfs_rw_access',
    s3.secret.key = 'seaweedfs_rw_secret',
    s3.path.style.access = 'true',
    database.name = 'demo_db',
    table.name = 'demo_table',
    create_table_if_not_exists = 'true'
);
```
```
set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

cluster_name := "quasar"
namespace := "quasar"

risingwave_host := "localhost"
risingwave_port := "4567"
risingwave_db := "dev"
risingwave_user := "root"

catalog_url := "http://127.0.0.1:8181"
# DuckDBのS3 secret用（スキームなし）
s3_endpoint := "127.0.0.1:8333"
s3_region := "us-east-1"
s3_access_key := "seaweedfs_rw_access"
s3_secret_key := "seaweedfs_rw_secret"

table_bucket := "iceberg-bucket"
iceberg_namespace := "demo_db"
iceberg_table := "demo_table"

nats_subject := "tests.demo"
nats_message_prefix := "Hello RisingWave!"
default_limit := "10"

default:
    @just --list

# デモ環境を一発構築し、ダミーデータ投入と自動クエリまで実行する
up: _ensure-cluster _setup-core _expose-ports _setup-iceberg
    #!/usr/bin/env bash
    set -euo pipefail
    just seed 5 1

    echo "=== Waiting for RisingWave -> Iceberg sync ==="
    for i in $(seq 1 20); do
        if out=$(just query {{default_limit}} 2>/dev/null) && echo "$out" | grep -q "{{nats_message_prefix}}"; then
            echo "$out"
            echo ""
            echo "Demo is ready! Run 'just query' or 'just seed' anytime."
            exit 0
        fi
        sleep 3
    done

    just query {{default_limit}}

# クラスタとポートフォワードを一発で削除する
down:
    -pkill -f "kubectl port-forward -n {{namespace}}" 2>/dev/null || true
    -kind delete cluster --name {{cluster_name}}

# ダミーデータを追加投入する
seed count="5" interval="1":
    NAMESPACE={{namespace}} \
    NATS_SUBJECT="{{nats_subject}}" \
    PUBLISH_INTERVAL_SECONDS={{interval}} \
    MESSAGE_PREFIX="{{nats_message_prefix}}" \
    START_ID=1 \
    COUNT={{count}} \
    bash ./scripts/publish_nats.sh

# Icebergテーブルを手動クエリする
query limit=default_limit: _expose-ports
    @echo "=== Querying Data from Iceberg Table via DuckDB ==="
    @sed \
        -e 's#__CATALOG_URL__#{{catalog_url}}#g' \
        -e 's#__S3_ENDPOINT__#{{s3_endpoint}}#g' \
        -e 's#__S3_REGION__#{{s3_region}}#g' \
        -e 's#__S3_ACCESS_KEY__#{{s3_access_key}}#g' \
        -e 's#__S3_SECRET_KEY__#{{s3_secret_key}}#g' \
        -e 's#__TABLE_BUCKET__#{{table_bucket}}#g' \
        -e 's#__ICEBERG_NAMESPACE__#{{iceberg_namespace}}#g' \
        -e 's#__ICEBERG_TABLE__#{{iceberg_table}}#g' \
        -e 's#__QUERY_LIMIT__#{{limit}}#g' \
        ./sql/query_iceberg.duckdb.sql | uv tool run --from duckdb-cli duckdb

# RisingWaveにpsqlで直接接続する（デバッグ用）
psql: _expose-ports
    psql -h {{risingwave_host}} -p {{risingwave_port}} -d {{risingwave_db}} -U {{risingwave_user}}

# --- 以下は内部用レシピ（just --list には表示されない） ---

_psql file:
    psql -h {{risingwave_host}} -p {{risingwave_port}} -d {{risingwave_db}} -U {{risingwave_user}} -f {{file}}

_port-forward svc local_port remote_port:
    #!/usr/bin/env bash
    set -euo pipefail
    if (echo >/dev/tcp/127.0.0.1/{{local_port}}) 2>/dev/null; then
        exit 0
    fi
    kubectl port-forward -n {{namespace}} "svc/{{svc}}" "{{local_port}}:{{remote_port}}" &>/dev/null &
    for _ in $(seq 1 15); do
        if (echo >/dev/tcp/127.0.0.1/{{local_port}}) 2>/dev/null; then
            echo "port-forward svc/{{svc}} ({{local_port}}:{{remote_port}}) ready."
            exit 0
        fi
        sleep 1
    done
    echo "Timed out waiting for port-forward on 127.0.0.1:{{local_port}}" >&2
    exit 1

_expose-ports:
    @just _port-forward risingwave 4567 4567
    @just _port-forward seaweedfs-s3 8181 8181
    @just _port-forward seaweedfs-s3 8333 8333

_ensure-cluster:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! kind get clusters 2>/dev/null | grep -qx "{{cluster_name}}"; then
        kind create cluster --name {{cluster_name}}
    fi
    kubectl create namespace {{namespace}} --dry-run=client -o yaml | kubectl apply -f -

_helm-install release chart values:
    #!/usr/bin/env bash
    set -euo pipefail
    status=$(helm status "{{release}}" -n "{{namespace}}" 2>/dev/null | awk '/^STATUS:/ {print $2}' || true)
    if [[ "$status" == "failed" || "$status" == "pending-install" || "$status" == "pending-upgrade" ]]; then
        echo "Cleaning up previous {{release}} release (status: $status)..."
        helm uninstall "{{release}}" -n "{{namespace}}" || true
    fi
    helm upgrade --install "{{release}}" "{{chart}}" -n "{{namespace}}" -f "{{values}}"

_setup-core:
    #!/usr/bin/env bash
    set -euo pipefail
    helm repo add nats https://nats-io.github.io/k8s/helm/charts/ --force-update
    helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm --force-update
    helm repo add risingwavelabs https://risingwavelabs.github.io/helm-charts/ --force-update
    helm repo update nats seaweedfs risingwavelabs

    just _helm-install nats nats/nats charts/nats-values-dev.yaml
    kubectl rollout status statefulset/nats -n {{namespace}} --timeout=5m

    just _helm-install nack nats/nack charts/nack-values-dev.yaml
    kubectl rollout status deployment/nack -n {{namespace}} --timeout=5m

    kubectl apply -f manifests/nats.yaml
    kubectl wait -n {{namespace}} --for=condition=Ready stream/quasar-stream --timeout=60s

    just _helm-install seaweedfs seaweedfs/seaweedfs charts/seaweedfs-values-dev.yaml
    kubectl rollout status statefulset/seaweedfs-master -n {{namespace}} --timeout=5m
    kubectl rollout status statefulset/seaweedfs-volume -n {{namespace}} --timeout=5m
    kubectl rollout status statefulset/seaweedfs-filer -n {{namespace}} --timeout=5m
    kubectl rollout status deployment/seaweedfs-s3 -n {{namespace}} --timeout=5m

    just _helm-install risingwave risingwavelabs/risingwave charts/risingwave-values-dev.yaml
    for res in $(kubectl get deployment,statefulset -n {{namespace}} -l app.kubernetes.io/instance=risingwave -o name); do
        kubectl rollout status "$res" -n {{namespace}} --timeout=10m
    done

_setup-iceberg:
    NAMESPACE={{namespace}} \
    CATALOG_URL={{catalog_url}} \
    TABLE_BUCKET={{table_bucket}} \
    ICEBERG_NAMESPACE={{iceberg_namespace}} \
    S3_REGION={{s3_region}} \
    S3_ACCESS_KEY={{s3_access_key}} \
    S3_SECRET_KEY={{s3_secret_key}} \
    bash ./scripts/setup_iceberg_environment.sh
    just _psql ./sql/create_source.sql
    just _psql ./sql/create_mv_nats_tests.sql
    just _psql ./sql/create_iceberg_sink.sql
```
