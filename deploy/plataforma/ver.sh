#!/usr/bin/env bash
# Abre la plataforma ya levantada: conecta kubectl al clúster, muestra el
# estado, imprime los accesos y abre Grafana, Argo CD, Prometheus y
# Alertmanager en el navegador. Ctrl+C cierra los túneles.
set -euo pipefail
export AWS_REGION=${AWS_REGION:-us-east-1} EKS_CLUSTER=${EKS_CLUSTER:-filtros}

aws eks update-kubeconfig --name "$EKS_CLUSTER" --region "$AWS_REGION" >/dev/null

echo "== Nodos";        kubectl get nodes -L topology.kubernetes.io/zone
echo "== Argo CD";      kubectl -n argocd get applications.argoproj.io
echo "== Servicio";     kubectl -n filtros get pods,hpa,pdb
echo "== Velero";       kubectl -n velero get backupstoragelocations,schedules

grafana=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
argo=$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)

pids=()
tunel() { kubectl -n "$1" port-forward "svc/$2" "$3" >/dev/null 2>&1 & pids+=($!); }
trap 'kill "${pids[@]}" 2>/dev/null' EXIT
tunel monitoring kube-prometheus-stack-grafana      3000:80
tunel argocd     argocd-server                      8080:443
tunel monitoring kube-prometheus-stack-prometheus   9090:9090
tunel monitoring kube-prometheus-stack-alertmanager 9093:9093
sleep 3

cat <<EOF

== Accesos
Grafana       http://localhost:3000    admin / $grafana
Argo CD       https://localhost:8080   admin / $argo   (acepta el certificado)
Prometheus    http://localhost:9090
Alertmanager  http://localhost:9093

Ctrl+C para cerrar los túneles. Para apagar el clúster:
  deploy/plataforma/apagar.sh --yes
EOF

if command -v xdg-open >/dev/null; then
  for url in http://localhost:3000 https://localhost:8080 http://localhost:9090 http://localhost:9093; do
    xdg-open "$url" >/dev/null 2>&1 &
  done
fi
wait
