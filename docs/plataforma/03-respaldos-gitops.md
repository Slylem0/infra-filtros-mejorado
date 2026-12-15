# Respaldos, GitOps y resiliencia

## Verificación local

Desde la raíz, con Bash, Helm 3 o 4, kubectl, ShellCheck y actionlint, ejecuta lo siguiente.
Los renderizados descargan los charts públicos. Ningún comando de este bloque usa el API de un clúster.

```bash
shellcheck -x deploy/plataforma/*/*.sh
actionlint .github/workflows/{validar,desplegar,medir}.yml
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

[Levantar](README.md) utiliza Pod Identity y S3. El rol de Velero
puede crear volúmenes e instantáneas en la región y eliminar snapshots
con la etiqueta `velero.io/backup`. Usa una cuenta de laboratorio aislada.

Velero 12.2.6 instala el servidor v1.18.2 y el
[plugin AWS v1.14.0](https://github.com/vmware-tanzu/velero-plugin-for-aws/tree/v1.14.0).
El Schedule `velero-diario` respalda `filtros` y `monitoring` a las 06:00 UTC
(01:00 en Bogotá). Guarda los objetos en S3 con SSE-S3, versionado y bloqueo
público. Las instantáneas nativas permanecen en EBS. El TTL de 168 horas
rige los backups de Velero. Configura aparte el ciclo de vida de versiones
no actuales en S3 para controlar el costo. Los snapshots no garantizan
consistencia transaccional. Programa pausas de escritura si son necesarias.

## Despliegue y propiedad de recursos

El [flujo integrado](README.md) instala Argo CD 10.20.12 con imagen
v3.6.6. La raíz plataforma administra filtros y monitoring con prune y
selfHeal. Antes de restaurar recursos gestionados pausa la sincronización
automática de la raíz y luego de las hijas. Reconcilia el contenido de Git
antes de reactivarlas. El ensayo usa un namespace independiente.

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
