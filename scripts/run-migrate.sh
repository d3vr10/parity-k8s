#!/usr/bin/env bash
# Run Atlas migrations once Postgres and db-* secrets in namespace parity exist.
set -euo pipefail

: "${IMAGE_REGISTRY:?}"
: "${IMAGE_TAG:?}"
: "${MIGRATE_NAMESPACE:=parity}"

kubectl -n postgres wait --for=condition=Ready cluster/parity-pg --timeout=300s

for db in identity profiles matching calls chat moderation presence; do
  kubectl -n "$MIGRATE_NAMESPACE" wait --for=jsonpath='{.data.url}' "secret/db-${db}" --timeout=180s
done

pairs=()
for db in identity profiles matching calls chat moderation presence; do
  url="$(kubectl -n "$MIGRATE_NAMESPACE" get secret "db-${db}" -o jsonpath='{.data.url}' | base64 -d)"
  pairs+=("${db}=${url}")
done
joined="$(IFS=','; echo "${pairs[*]}")"

job="parity-migrate-$(echo "$IMAGE_TAG" | tr -c 'A-Za-z0-9' '-' | cut -c1-40)"
kubectl -n "$MIGRATE_NAMESPACE" delete job "$job" --ignore-not-found --wait=true

kubectl -n "$MIGRATE_NAMESPACE" create -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${job}
  labels:
    app.kubernetes.io/part-of: parity
    app.kubernetes.io/name: parity-migrate
spec:
  ttlSecondsAfterFinished: 600
  backoffLimit: 2
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: migrate
          image: ${IMAGE_REGISTRY}/parity-migrate:${IMAGE_TAG}
          imagePullPolicy: IfNotPresent
          env:
            - name: PARITY_MIGRATE_URLS
              value: "${joined}"
EOF

kubectl -n "$MIGRATE_NAMESPACE" wait --for=condition=complete "job/${job}" --timeout=300s
echo "migrations complete"
