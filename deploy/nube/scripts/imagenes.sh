#!/usr/bin/env bash
# Operaciones exclusivamente locales sobre una copia de deploy/nube.
set -euo pipefail
cd "$(dirname "$0")/.."
case ${1:-} in
  promover)
    registro=${2:?Registro ECR}
    sha=${3:?SHA}
    [[ $registro =~ ^[0-9]{12}\.dkr\.ecr\.us-east-1\.amazonaws\.com$ && $sha =~ ^[0-9a-f]{40}$ ]] || exit 2
    sed -i -E "/^  - name: trabajador$/,/^    newTag:/ {
      s|^    newName: .*|    newName: $registro/trabajador|
      s|^    newTag: .*|    newTag: \"$sha\"|
    }" kustomization.yaml
    kubectl kustomize . | grep -F "image: $registro/trabajador:$sha"
    ;;
  medir)
    imagen=${2:?Imagen promovida}
    replicas=${3:?Réplicas disponibles}
    [[ $imagen =~ ^([0-9]{12}\.dkr\.ecr\.us-east-1\.amazonaws\.com)/trabajador:([0-9a-f]{40})$ ]] || exit 2
    registro=${BASH_REMATCH[1]}
    sha=${BASH_REMATCH[2]}
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    cp medicion/*.yaml "$tmp/"
    cat >> "$tmp/kustomization.yaml" <<YAML
images:
  - {name: despachador, newName: "$registro/despachador", newTag: "$sha"}
  - {name: lote, newName: "$registro/despachador", newTag: "lote-$sha"}
YAML
    kubectl kustomize "$tmp" | kubectl set env --local -f - --containers=despachador \
      ENTORNO=eks TRABAJADORES="$replicas" -o yaml
    ;;
  *) exit 2 ;;
esac
