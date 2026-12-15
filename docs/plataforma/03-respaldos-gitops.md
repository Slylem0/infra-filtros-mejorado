# Respaldos, GitOps y resiliencia

## Verificación local

Desde la raíz, con Bash, Helm 3 o 4, kubectl, ShellCheck y actionlint, ejecuta lo siguiente.
Los renderizados descargan los charts públicos. Ningún comando de este bloque usa el API de un clúster.

```bash
shellcheck deploy/plataforma/*/*.sh
actionlint .github/workflows/{validar,plataforma}.yml
kubectl kustomize deploy/nube > /tmp/nube.yaml
deploy/plataforma/velero/instalar.sh template > /tmp/velero.yaml
deploy/plataforma/argocd/instalar.sh template > /tmp/argocd.yaml
```

[validar.yml](../../.github/workflows/validar.yml) instala kubeconform 0.7.0
y extrae los esquemas de las CRD para validar los recursos personalizados.
Omite las definiciones de CRD. Usa los esquemas de Kubernetes 1.32 y
kind 0.27.0 con nodo v1.32.2 para el e2e. El ensayo crea una réplica del
trabajador con 100m de CPU solicitada, el ConfigMap y el Service. Comprueba
`/healthz` por port-forward. El PVC y el Job quedan fuera de esa prueba.
Para repetirla se necesita Docker y acceso a las imágenes y paquetes del Dockerfile.
Si faltan herramientas locales, las versiones usadas para las comprobaciones
son ShellCheck del sistema, actionlint 1.7.9 y kubeconform 0.7.0.

## Preparación inicial en us-east-1

Los siguientes pasos modifican AWS y Kubernetes. Usa un clúster de pruebas,
AWS CLI v2, jq, gettext (envsubst) y un contexto verificado. Instala previamente
el agente de EKS Pod Identity y el controlador EBS CSI con una StorageClass
gp3 predeterminada. Reserva un bucket exclusivo y un nombre de rol
`velero-<cluster>`. El script actualiza la configuración de ambos y la
asociación de la cuenta de servicio si ya existen. Usa un nombre de clúster
de hasta 57 caracteres.

```bash
export AWS_REGION=us-east-1 EKS_CLUSTER=nombre-del-cluster
export VELERO_BUCKET=nombre-global-unico-del-bucket
deploy/plataforma/velero/preparar.sh
```

Ejecuta la preparación con permisos administrativos limitados a crear y
configurar ese bucket, administrar y pasar el rol y gestionar la asociación
de Pod Identity. La [confianza del rol](https://docs.aws.amazon.com/eks/latest/userguide/pod-id-role.html)
restringe clúster, namespace y cuenta de servicio `velero/velero`.
El rol tiene acceso a objetos de ese bucket y a las operaciones de EBS en
us-east-1. Solo permite borrar snapshots con la etiqueta `velero.io/backup`.
En cuentas compartidas, esa etiqueta también puede existir en respaldos de
otros clústeres. Usa una cuenta aislada para la demo. Las claves KMS propias
requieren permisos adicionales.

Velero 12.2.6 instala el servidor v1.18.2 y el
[plugin AWS v1.14.0](https://github.com/vmware-tanzu/velero-plugin-for-aws/tree/v1.14.0).
El Schedule `velero-diario` respalda `filtros` y `monitoring` a las 06:00 UTC
(01:00 en Bogotá). Guarda los objetos en S3 con SSE-S3, versionado y bloqueo
público. Las instantáneas nativas permanecen en EBS. El TTL de 168 horas
rige los backups de Velero. Configura aparte el ciclo de vida de versiones
no actuales en S3 para controlar el costo. Los snapshots no garantizan
consistencia transaccional. Programa pausas de escritura si son necesarias.

## Despliegue y propiedad de recursos

1. Integra `deploy/plataforma/observabilidad/instalar.sh`. Sin argumentos
   debe instalar los charts fijados en `monitoring`. Con `template` debe
   emitir exclusivamente YAML de Helm con sus CRD, sin acceder al clúster.
   CI avisa mientras falte la carpeta. La instalación exige además
   `observabilidad/kustomization.yaml` con los recursos complementarios que
   gestionará Argo. Excluye valores Helm y objetos ya gestionados por Helm.
2. Configura las variables de GitHub `AWS_REGION`, `EKS_CLUSTER` y
   `VELERO_BUCKET`, y el secreto `AWS_ROLE_ARN`. Actualiza la confianza
   OIDC al repositorio `Slylem0/infra-filtros-mejorado` y rama `main`.
   El rol requiere leer ECR, describir EKS y permisos Kubernetes para
   gestionar releases, namespaces, RBAC y CRD. El rol limitado a filtros
   del flujo base puede ser insuficiente. Protege main y revisa los cambios
   a las Applications porque el proyecto default tiene permisos amplios.
3. Espera la publicación de `trabajador:<SHA>` en ECR para el commit de main.
   Ejecuta **Instalar plataforma** en Actions. Comparte grupo de concurrencia
   con desplegar. Instala observabilidad, Velero y Argo CD (chart 10.20.12,
   imagen v3.6.6). Si el repositorio es privado, registra sus credenciales de
   lectura en Argo mediante un Secret externo.
4. Comprueba la sincronización y el almacenamiento después del flujo.
   El éxito del instalador indica que se aplicó la raíz. La reconciliación
   de las hijas es asíncrona.

```bash
kubectl -n argocd get applications.argoproj.io
kubectl -n velero get backupstoragelocations.velero.io,schedules.velero.io,backups.velero.io
kubectl -n filtros get deployments,pvc
```

La raíz `plataforma` lee el chart local de aplicaciones desde main.
Las hijas siguen `deploy/nube` y `deploy/plataforma/observabilidad` con
prune y selfHeal. Se excluye el Job despachador porque su TTL provocaría
nuevas ejecuciones. Argo conserva el SHA de la última instalación manual.
**Antes de activar GitOps permanente**, adapta `desplegar.yml` para publicar
imágenes, promover el SHA de la raíz y ejecutar el Job después del rollout,
sin volver a aplicar el Deployment. De lo contrario, Argo puede revertir
la imagen y las réplicas de ese flujo. Revisa en especial las eliminaciones
de namespace y PVC en Git. Pausa la sincronización de la raíz y las hijas
antes de restaurar recursos gestionados o desmontar el clúster.

## Ensayos en un entorno desechable

Indica explícitamente el contexto esperado. El ensayo de Velero crea un
namespace único con un PVC, escribe una marca, exige un backup completo
con una instantánea, borra el namespace y restaura el volumen. Compara el
archivo y limpia el namespace tras el éxito. Si falla, revisa los recursos
impresos antes de limpiarlos. El respaldo de prueba expira en 24 horas.

```bash
set -o pipefail
mkdir -p docs/evidencia/plataforma
deploy/plataforma/velero/probar.sh CONTEXTO 2>&1 | tee "docs/evidencia/plataforma/restore-$(date +%s).log"
```

Para caos, usa un nodo programable con un trabajador y deja capacidad
para tres réplicas en los demás nodos. Con solicitudes de 2 CPU por pod
puede hacer falta un cuarto nodo. Evita lotes activos. El drenaje respeta
los PDB, omite DaemonSets y **descarta los datos emptyDir de todos los pods
evacuados**. La eliminación directa de un pod no respeta el PDB.

```bash
deploy/plataforma/caos/probar.sh CONTEXTO NODO
```

El script elimina un trabajador fuera del nodo elegido y espera tres pods
Ready sin marca de eliminación. Luego mide desde el inicio del drenaje
hasta observar tres listos fuera del nodo, con muestreo cada dos segundos.
Guarda los tiempos y ubicaciones en `docs/evidencia/plataforma/caos-*.log`.
Comprueba también la salida del drenaje y ejecuta uncordon al salir.
Tras una interrupción abrupta verifica el estado del nodo manualmente.
Revisa los identificadores internos en la evidencia antes de compartirla.
