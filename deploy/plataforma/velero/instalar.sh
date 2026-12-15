#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
args=(velero velero --repo https://vmware-tanzu.github.io/helm-charts --version 12.2.6
      -n velero -f values.yaml)
if [[ -n ${CHART_DIR:-} ]]; then
  args=(velero "$CHART_DIR/velero-12.2.6.tgz" --version 12.2.6 -n velero -f values.yaml)
fi
if [[ ${1:-} == template ]]; then
  exec helm template "${args[@]}" --include-crds
fi
helm upgrade --install "${args[@]}" --create-namespace --wait --timeout 10m \
  --set-string "configuration.backupStorageLocation[0].bucket=${VELERO_BUCKET:?},configuration.backupStorageLocation[0].name=default,configuration.backupStorageLocation[0].provider=aws,configuration.backupStorageLocation[0].config.region=us-east-1"
kubectl -n velero wait backupstoragelocation.velero.io/default --for=jsonpath='{.status.phase}'=Available --timeout=3m
