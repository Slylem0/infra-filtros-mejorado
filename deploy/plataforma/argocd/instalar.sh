#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
args=(argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.12
      -n argocd -f values.yaml)
if [[ -n ${CHART_DIR:-} ]]; then
  args=(argocd "$CHART_DIR/argo-cd-10.20.12.tgz" --version 10.20.12 -n argocd -f values.yaml)
fi
if [[ ${1:-} == template ]]; then
  helm template "${args[@]}" --include-crds
  echo ---
  helm template plataforma apps
  exit
fi
helm upgrade --install "${args[@]}" --create-namespace --wait --timeout 10m
if [[ -n ${ARGO_TOKEN_FILE:-} ]]; then
  kubectl -n argocd create secret generic repo-filtros --dry-run=client -o yaml \
    --from-literal=type=git --from-literal=username=x-access-token \
    --from-literal=url=https://github.com/Slylem0/infra-filtros-mejorado \
    --from-file=password="$ARGO_TOKEN_FILE" |
    kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml |
    kubectl apply --server-side -f -
fi
kubectl apply -f raiz.yaml
