#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
for herramienta in aws eksctl gh jq kubectl helm openssl; do
  command -v "$herramienta" >/dev/null || { echo "Falta $herramienta" >&2; exit 2; }
done
# shellcheck source-path=SCRIPTDIR
source ../nube/scripts/comun.sh
repo=$GITHUB_REPOSITORY
privado=$(gh api "repos/$repo" --jq .private)
if [[ $privado == true ]]; then
  [[ -s ${ARGO_TOKEN_FILE:?Archivo absoluto con token de lectura de GitHub} ]] || exit 2
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export KUBECONFIG="$tmp/config"
../nube/scripts/bootstrap.sh
../nube/scripts/cluster.sh up
aws eks update-kubeconfig --name "$EKS_CLUSTER"
../nube/scripts/oidc.sh

# Evitar iniciar Argo con la etiqueta local o una promoción de otra cuenta.
promocion() {
  local manifiesto sha registro imagen detalle
  manifiesto=$(gh api "repos/$repo/contents/deploy/nube/kustomization.yaml?ref=main" \
    -H 'Accept: application/vnd.github.raw+json') || return 2
  registro="$cuenta.dkr.ecr.$AWS_REGION.amazonaws.com"
  grep -Fxq "    newName: $registro/trabajador" <<<"$manifiesto" || return 1
  sha=$(awk '$1=="newTag:" {gsub(/"/,"",$2); print $2}' <<<"$manifiesto")
  [[ $sha =~ ^[0-9a-f]{40}$ ]] || return 1
  for imagen in trabajador:$sha despachador:$sha despachador:lote-$sha; do
    detalle=$(existe ImageNotFoundException ecr describe-images --repository-name "${imagen%%:*}" \
      --image-ids "imageTag=${imagen#*:}") || return 2
    [[ $detalle != null ]] || return 1
  done
}
if promocion; then
  echo "Se reutiliza la promoción de main"
else
  [[ $? == 1 ]] || exit 1
  gh workflow run desplegar.yml --repo "$repo" --ref main
  limite=$((SECONDS+1200))
  until promocion; do
    [[ $? == 1 ]] || exit 1
    (( SECONDS < limite )) || { echo "Revise la publicación en Actions" >&2; exit 1; }
    sleep 20
  done
fi

./preparar.sh loki
./preparar.sh velero
./observabilidad/instalar.sh
./velero/instalar.sh
./argocd/instalar.sh

limite=$((SECONDS+900))
for app in plataforma monitoring filtros; do
  until kubectl -n argocd get application.argoproj.io "$app" -o json --ignore-not-found |
    jq -e '.status.sync.status=="Synced"' >/dev/null; do
    (( SECONDS < limite )) || { echo "Revise la Application $app" >&2; exit 1; }
    sleep 10
  done
done
until kubectl -n filtros get deploy trabajador -o json | jq -e '.status.availableReplicas >= 3' >/dev/null; do
  (( SECONDS < limite )) || exit 1
  sleep 5
done
kubectl -n filtros rollout status deployment/trabajador --timeout=5m
kubectl -n filtros get pods,hpa,pvc
