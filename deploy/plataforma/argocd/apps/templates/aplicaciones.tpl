{{ range $nombre, $ruta := dict "filtros" "deploy/nube" "monitoring" "deploy/plataforma/observabilidad/recursos" }}
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ $nombre }}
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Slylem0/infra-filtros-mejorado
    targetRevision: main
    path: {{ $ruta }}
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ $nombre }}
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true, ServerSideApply=true]
{{ end }}
