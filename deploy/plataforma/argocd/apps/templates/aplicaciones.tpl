{{ range $nombre, $ruta := dict "filtros" "deploy/nube" "monitoring" "deploy/plataforma/observabilidad" }}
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
    {{- if eq $nombre "filtros" }}
    kustomize:
      images:
        - trabajador={{ required "Falta registro" $.Values.registro }}/trabajador:{{ required "Falta SHA" $.Values.sha }}
      patches:
        - target:
            kind: Job
            name: despachador
          patch: |-
            $patch: delete
            apiVersion: batch/v1
            kind: Job
            metadata:
              name: despachador
              namespace: filtros
    {{- end }}
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ $nombre }}
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true, ServerSideApply=true]
{{ end }}
