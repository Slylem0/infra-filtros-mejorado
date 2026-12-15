#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
contexto=${1:?Indica contexto y nodo de prueba}
nodo=${2:?Indica el nodo a drenar}
[[ $(kubectl config current-context) == "$contexto" ]] || exit 2
k() { kubectl --context "$contexto" --request-timeout=30s "$@"; }
pods() { k -n filtros get pods -l app.kubernetes.io/name=trabajador "$@"; }
mkdir -p docs/evidencia/plataforma
archivo="docs/evidencia/plataforma/caos-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee "$archivo") 2>&1
echo "$(date -u -Is) contexto=$contexto nodo=$nodo"
k get node "$nodo" -o json | jq -e '.spec.unschedulable != true'
k -n filtros rollout status deployment/trabajador --timeout=2m
pods -o wide
elegido=$(pods -o json | jq -er --arg n "$nodo" '
  [.items[] | select(.metadata.deletionTimestamp == null and
    any(.status.conditions[]?; .type=="Ready" and .status=="True"))]
  | select(length >= 3) | map(select(.spec.nodeName != $n)) | .[0].metadata.name // empty')
recuperar() {
  local listas
  while (( SECONDS - inicio < 600 )); do
    listas=$(pods -o json | jq --arg excluir "$2" '
      [.items[] | select(.metadata.deletionTimestamp == null and
        .spec.nodeName != $excluir and any(.status.conditions[]?;
          .type=="Ready" and .status=="True"))] | length')
    echo "$1 segundos=$((SECONDS-inicio)) listas=$listas"
    if (( listas >= 3 )); then pods -o wide; return 0; fi
    sleep 2
  done
  pods -o wide
  return 1
}
inicio=$SECONDS
k -n filtros delete pod "$elegido" --wait=false
recuperar borrado ""
# El nodo debe seguir alojando al menos un trabajador al iniciar el drenaje.
pods --field-selector "spec.nodeName=$nodo" -o json | jq -e '.items | length > 0'
trap 'k uncordon "$nodo"' EXIT
inicio=$SECONDS
kubectl --context "$contexto" drain "$nodo" --ignore-daemonsets --delete-emptydir-data --timeout=8m &
drenaje=$!
resultado=0
recuperar drenaje "$nodo" || resultado=$?
wait "$drenaje"
exit "$resultado"
