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
nats_interval_seconds := "5"
default_limit := "10"

default:
    @just --list

show-config:
    @echo "cluster_name={{cluster_name}}"
    @echo "namespace={{namespace}}"
    @echo "risingwave={{risingwave_user}}@{{risingwave_host}}:{{risingwave_port}}/{{risingwave_db}}"
    @echo "catalog_url={{catalog_url}}"
    @echo "s3_endpoint={{s3_endpoint}}"
    @echo "table_bucket={{table_bucket}}"
    @echo "iceberg_table={{iceberg_namespace}}.{{iceberg_table}}"
    @echo "nats_subject={{nats_subject}}"

_psql file:
    psql -h {{risingwave_host}} -p {{risingwave_port}} -d {{risingwave_db}} -U {{risingwave_user}} -f {{file}}

_psql-query query:
    psql -h {{risingwave_host}} -p {{risingwave_port}} -d {{risingwave_db}} -U {{risingwave_user}} -tAc "{{query}}"

_port-forward svc local_port remote_port:
    #!/usr/bin/env bash
    set -euo pipefail
    if (echo >/dev/tcp/127.0.0.1/{{local_port}}) 2>/dev/null; then
        echo "Port {{local_port}} is already listening (skipping port-forward for svc/{{svc}})."
        exit 0
    fi
    kubectl port-forward -n {{namespace}} "svc/{{svc}}" "{{local_port}}:{{remote_port}}" &>/dev/null &
    for _ in $(seq 1 15); do
        if (echo >/dev/tcp/127.0.0.1/{{local_port}}) 2>/dev/null; then
            echo "port-forward for svc/{{svc}} ({{local_port}}:{{remote_port}}) is ready."
            exit 0
        fi
        sleep 1
    done
    echo "Timed out waiting for port-forward on 127.0.0.1:{{local_port}}" >&2
    exit 1

recreate-cluster:
    kind delete cluster --name {{cluster_name}}
    kind create cluster --name {{cluster_name}}
    kubectl create namespace {{namespace}}

setup-nats:
    helm repo add nats https://nats-io.github.io/k8s/helm/charts/ --force-update
    helm repo update nats
    helm upgrade --install nats nats/nats -n {{namespace}} -f charts/nats-values-dev.yaml --create-namespace --wait --timeout 2m
    helm upgrade --install nack nats/nack -n {{namespace}} -f charts/nack-values-dev.yaml --wait --timeout 2m
    kubectl apply -f manifests/nats.yaml
    kubectl wait -n {{namespace}} --for=condition=Ready stream/quasar-stream --timeout=60s
    kubectl get pods -n {{namespace}}
    kubectl get stream quasar-stream -n {{namespace}}

setup-seaweedfs:
    helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm --force-update
    helm repo update seaweedfs
    helm upgrade --install seaweedfs seaweedfs/seaweedfs -n {{namespace}} -f charts/seaweedfs-values-dev.yaml --create-namespace --wait --timeout 5m
    kubectl get pods -n {{namespace}}
    kubectl get svc seaweedfs-s3 -n {{namespace}}

setup-risingwave:
    helm repo add risingwavelabs https://risingwavelabs.github.io/helm-charts/ --force-update
    helm repo update risingwavelabs
    helm upgrade --install risingwave risingwavelabs/risingwave -n {{namespace}} -f charts/risingwave-values-dev.yaml --create-namespace --wait --timeout 5m
    just _port-forward risingwave 4567 4567
    kubectl get pods -n {{namespace}}

setup-risingwave-source:
    just _psql ./sql/create_source.sql

setup-risingwave-mv: setup-risingwave-source
    just _psql ./sql/create_mv_nats_tests.sql

test-connection-nats-to-risingwave: setup-risingwave-source
    NAMESPACE={{namespace}} NATS_SUBJECT="tests.demo" MESSAGE_ID=1 MESSAGE_BODY="Hello RisingWave!" CREATED_AT="2026-06-17 00:00:00" COUNT=1 APPEND_COUNTER=false bash ./scripts/publish_nats.sh
    just _psql ./sql/create_mv_nats_tests.sql
    for i in $(seq 1 15); do \
        count=$(just _psql-query "SELECT count(*) FROM mv_nats_tests;" 2>/dev/null || echo 0); \
        if [ "${count:-0}" -gt 0 ]; then break; fi; \
        sleep 1; \
    done
    just _psql ./sql/query_mv_nats_tests.sql

port-forward-iceberg:
    just _port-forward seaweedfs-s3 8181 8181

port-forward-seaweedfs-s3:
    just _port-forward seaweedfs-s3 8333 8333

expose-iceberg: port-forward-iceberg port-forward-seaweedfs-s3

setup-iceberg-environment:
    NAMESPACE={{namespace}} \
    CATALOG_URL={{catalog_url}} \
    TABLE_BUCKET={{table_bucket}} \
    ICEBERG_NAMESPACE={{iceberg_namespace}} \
    S3_REGION={{s3_region}} \
    S3_ACCESS_KEY={{s3_access_key}} \
    S3_SECRET_KEY={{s3_secret_key}} \
    bash ./scripts/setup_iceberg_environment.sh

setup-iceberg-pipeline: setup-risingwave-mv
    just _psql ./sql/create_iceberg_sink.sql

core-up: setup-nats setup-seaweedfs setup-risingwave

iceberg-up: expose-iceberg setup-iceberg-environment setup-iceberg-pipeline

platform-up: core-up iceberg-up

publish-nats subject=nats_subject interval=nats_interval_seconds prefix=nats_message_prefix start_id="1" count="0":
    NAMESPACE={{namespace}} \
    NATS_SUBJECT="{{subject}}" \
    PUBLISH_INTERVAL_SECONDS={{interval}} \
    MESSAGE_PREFIX="{{prefix}}" \
    START_ID={{start_id}} \
    COUNT={{count}} \
    bash ./scripts/publish_nats.sh

ingest-once message=nats_message_prefix id="1" subject=nats_subject created_at="":
    NAMESPACE={{namespace}} \
    NATS_SUBJECT="{{subject}}" \
    MESSAGE_ID={{id}} \
    MESSAGE_BODY="{{message}}" \
    CREATED_AT="{{created_at}}" \
    COUNT=1 \
    APPEND_COUNTER=false \
    bash ./scripts/publish_nats.sh

query-iceberg limit=default_limit namespace_name=iceberg_namespace table=iceberg_table table_bucket_name=table_bucket:
    echo "=== Querying Data from Iceberg Table via DuckDB ==="
    sed \
        -e 's#__CATALOG_URL__#{{catalog_url}}#g' \
        -e 's#__S3_ENDPOINT__#{{s3_endpoint}}#g' \
        -e 's#__S3_REGION__#{{s3_region}}#g' \
        -e 's#__S3_ACCESS_KEY__#{{s3_access_key}}#g' \
        -e 's#__S3_SECRET_KEY__#{{s3_secret_key}}#g' \
        -e 's#__TABLE_BUCKET__#{{table_bucket_name}}#g' \
        -e 's#__ICEBERG_NAMESPACE__#{{namespace_name}}#g' \
        -e 's#__ICEBERG_TABLE__#{{table}}#g' \
        -e 's#__QUERY_LIMIT__#{{limit}}#g' \
        ./sql/query_iceberg.duckdb.sql | uv tool run --from duckdb-cli duckdb

query-iceberg-ready limit=default_limit: expose-iceberg
    just query-iceberg {{limit}}
