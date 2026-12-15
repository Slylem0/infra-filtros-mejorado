# Plataforma EKS

1. [Servicio, almacenamiento y despliegue base](../../deploy/nube/README.md)
2. Observabilidad en `monitoring` con kube-prometheus-stack, Loki y Alloy. La integración espera los archivos de `deploy/plataforma/observabilidad`.
3. [Respaldos, GitOps, CI y pruebas de resiliencia](03-respaldos-gitops.md)

Cada PR ejecuta [Validar plataforma](../../.github/workflows/validar.yml).
[Instalar plataforma](../../.github/workflows/plataforma.yml) se ejecuta manualmente desde `main`.
