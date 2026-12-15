#!/usr/bin/env bash
set -euo pipefail
contexto=${1:?Indica el contexto de prueba}
[[ $(kubectl config current-context) == "$contexto" ]] || exit 2
k() { kubectl --context "$contexto" "$@"; }
ns="prueba-velero-$(date +%s)-$RANDOM"
echo "Contexto $contexto, namespace desechable $ns"
k create namespace "$ns"
k -n "$ns" create -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: datos}
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 1Gi}}
YAML
montar() {
  k -n "$ns" create -f - <<YAML
apiVersion: v1
kind: Pod
metadata: {name: prueba}
spec:
  automountServiceAccountToken: false
  securityContext: {runAsUser: 10001, fsGroup: 10001, runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: prueba
      image: busybox:1.37.0
      command: [sleep, "3600"]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      volumeMounts: [{name: datos, mountPath: /datos}]
  volumes:
    - name: datos
      persistentVolumeClaim: {claimName: datos}
YAML
  k -n "$ns" wait pod/prueba --for=condition=Ready --timeout=5m
  k -n "$ns" get pvc datos
}
esperar() {
  local fase
  for ((i=0; i<180; i++)); do
    fase=$(k -n velero get "$1/$ns" -o jsonpath='{.status.phase}')
    case "$fase" in
      Completed) k -n velero get "$1/$ns" -o json | jq -e '.status | select((.errors // 0)==0)'; return ;;
      *Failed*) k -n velero describe "$1/$ns"; return 1 ;;
    esac
    sleep 5
  done
  echo "Tiempo agotado en $1" >&2
  return 1
}
montar
# El shell del pod expande el argumento posicional.
# shellcheck disable=SC2016
k -n "$ns" exec prueba -- sh -c 'echo "$1" > /datos/marca && sync' sh "$ns"
k -n "$ns" delete pod prueba
k -n velero create -f - <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata: {name: $ns}
spec: {includedNamespaces: [$ns], snapshotVolumes: true, ttl: 24h}
YAML
esperar backups.velero.io
k -n velero get backups.velero.io "$ns" -o json | jq -e '.status.volumeSnapshotsCompleted == 1'
# Velero marca el backup como Completed apenas EC2 acepta el snapshot, pero el
# snapshot sigue en "pending" unos minutos: restaurar antes falla con
# IncorrectState. Se espera a que EC2 lo de por terminado.
echo "Esperando a que el snapshot EBS quede completed"
aws ec2 wait snapshot-completed --region "${AWS_REGION:-us-east-1}" \
  --filters "Name=tag:velero.io/backup,Values=$ns"
k delete namespace "$ns" --timeout=5m
k -n velero create -f - <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata: {name: $ns}
spec: {backupName: $ns, restorePVs: true}
YAML
esperar restores.velero.io
k -n "$ns" get pvc datos
montar
marca=$(k -n "$ns" exec prueba -- cat /datos/marca)
[[ $marca == "$ns" ]]
echo "Restauración verificada $(date -u -Is), marca recuperada $marca"
k delete namespace "$ns" --timeout=5m
