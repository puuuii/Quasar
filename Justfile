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
