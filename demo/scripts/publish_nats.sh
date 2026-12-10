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
