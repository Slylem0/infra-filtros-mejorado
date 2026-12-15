#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source-path=SCRIPTDIR
source ../nube/scripts/comun.sh
[[ ${1:-} == --yes && ( $# == 1 || ( $# == 2 && $2 == --borrar-buckets ) ) ]] || {
  echo "Uso: $0 --yes [--borrar-buckets]" >&2
  exit 2
}

borrar_bucket() {
  local nombre=$1 error pagina objetos
  local args=(--bucket "$nombre" --expected-bucket-owner "$cuenta")
  if ! error=$(aws s3api head-bucket "${args[@]}" 2>&1); then
    [[ $error == *'(404)'* ]] && return 0
    echo "$error" >&2
    return 1
  fi
  aws s3api get-bucket-tagging "${args[@]}" --output json |
    jq -e --arg c "$EKS_CLUSTER" 'any(.TagSet[]; .Key=="filtros-sesion" and .Value==$c)' >/dev/null
  # Volver siempre a la primera página para incluir las versiones y los marcadores.
  while true; do
    pagina=$(aws s3api list-object-versions "${args[@]}" --no-paginate --max-keys 1000 --output json)
    objetos=$(jq -c '{Objects:[(.Versions[]?,.DeleteMarkers[]?) | {Key,VersionId}],Quiet:false}' <<<"$pagina")
    [[ $(jq '.Objects|length' <<<"$objetos") != 0 ]] || break
    aws s3api delete-objects "${args[@]}" --delete "$objetos" --output json |
      jq -e '(.Errors // []) | length==0' >/dev/null
  done
  aws s3api delete-bucket "${args[@]}"
  aws s3api wait bucket-not-exists --bucket "$nombre"
}

../nube/scripts/cluster.sh down --yes
if [[ ${2:-} == --borrar-buckets ]]; then
  borrar_bucket "$LOKI_BUCKET"
  borrar_bucket "$VELERO_BUCKET"
else
  echo "Se conservan $LOKI_BUCKET y $VELERO_BUCKET."
fi
echo "Revise el almacenamiento ECR y las instantáneas Velero de la cuenta en $AWS_REGION."
aws ec2 describe-snapshots --owner-ids self --filters 'Name=tag-key,Values=velero.io/backup' \
  --query 'Snapshots[].{id:SnapshotId,volumen:VolumeId,GiB:VolumeSize,etiquetas:Tags}' --output json
