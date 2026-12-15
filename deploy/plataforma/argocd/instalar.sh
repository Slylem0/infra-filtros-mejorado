#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
args=(argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.12
      -n argocd -f values.yaml)
if [[ ${1:-} == template ]]; then
  helm template "${args[@]}" --include-crds
  echo ---
  helm template plataforma apps --set-string registro=example.org,sha=0123456789abcdef
  exit
fi
[[ ${REGISTRO:?} =~ ^[0-9]{12}\.dkr\.ecr\.us-east-1\.amazonaws\.com$ && ${IMAGEN_SHA:?} =~ ^[0-9a-f]{40}$ ]] || exit 2
helm upgrade --install "${args[@]}" --create-namespace --wait --timeout 10m
envsubst < raiz.yaml | kubectl apply -f -
