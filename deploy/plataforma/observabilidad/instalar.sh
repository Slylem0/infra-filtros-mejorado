#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ ${1:-} != template ]] || LOKI_BUCKET=prueba-local
: "${LOKI_BUCKET:?Indica el bucket S3 dedicado a Loki}"
: "${LOKI_SA:=loki}"
[[ $LOKI_BUCKET =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $LOKI_SA =~ ^[a-z][a-z0-9-]{0,62}$ ]] || {
  echo "Bucket o cuenta de servicio inválidos" >&2
  exit 1
}

case ${1:-} in
  --render|template) modo=local ;;
  '') modo=instalar ;;
  *) echo "Uso: $0 [--render]" >&2; exit 2 ;;
esac

chart() {
  local release=$1 nombre=$2 version=$3 repo=$4 archivo=$5
  shift 5
  local origen=("$nombre" --repo "https://$repo.github.io/helm-charts")
  if [[ -n ${CHART_DIR:-} ]]; then
    origen=("$CHART_DIR/$nombre-$version.tgz")
  fi
  local args=("$release" "${origen[@]}" --version "$version" -n monitoring -f "$archivo" "$@")
  if [[ $modo == local ]]; then
    helm template "${args[@]}" --include-crds
  else
    helm upgrade --install "${args[@]}" --wait --timeout 15m
  fi
}

if [[ $modo == instalar ]]; then
  kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
  secreto=$(kubectl -n monitoring get secret grafana-admin --ignore-not-found -o name)
  if [[ -z $secreto ]]; then
    openssl rand -hex 32 | tr -d '\n' |
      kubectl -n monitoring create secret generic grafana-admin \
        --from-literal=admin-user=admin --from-file=admin-password=/dev/stdin
  fi
fi

chart kube-prometheus-stack kube-prometheus-stack 96.2.2 prometheus-community stack.yaml
chart loki loki 7.7.0 grafana loki.yaml \
  --set-string "serviceAccount.name=$LOKI_SA" \
  --set-string "loki.storage.bucketNames.chunks=$LOKI_BUCKET,loki.storage.bucketNames.ruler=$LOKI_BUCKET,loki.storage.bucketNames.admin=$LOKI_BUCKET"
chart alloy alloy 1.17.0 grafana alloy.yaml
if [[ $modo == instalar ]]; then
  kubectl wait --for=condition=Established --timeout=3m \
    crd/servicemonitors.monitoring.coreos.com crd/prometheusrules.monitoring.coreos.com
fi
