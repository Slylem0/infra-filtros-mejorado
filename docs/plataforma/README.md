# Plataforma EKS

## Levantar

Usa una cuenta de laboratorio con credenciales administrativas temporales,
una VPC dedicada y nombres exclusivos. Integra primero esta versión en
`main` de `Slylem0/infra-filtros-mejorado`. Desde un checkout actualizado
necesitas Bash, AWS CLI v2, eksctl, kubectl, Helm, jq, OpenSSL y `gh`
autenticado con acceso a Actions, variables y secretos de ese repositorio.
Habilita Actions y permite que el `GITHUB_TOKEN` de desplegar escriba en
main. Si las reglas exigen PR para ese actor, la promoción fallará.
Revisa especialmente los cambios en la raíz Argo, que usa el proyecto default.

Para un repositorio privado exporta `ARGO_TOKEN_FILE` con la ruta absoluta
a un archivo fuera del repo con un token de solo lectura de contenidos,
sin salto de línea. Se copia a un Secret de Argo. No uses el token de
administración de gh. Para descargar charts desde sus repositorios deja
`CHART_DIR` sin definir.

```bash
export AWS_REGION=us-east-1 EKS_CLUSTER=filtros
deploy/plataforma/levantar.sh
aws eks update-kubeconfig --name "$EKS_CLUSTER"
contexto=$(kubectl config current-context)
```

El instalador usa un kubeconfig temporal. El segundo comando configura
tu terminal para las pruebas. Conserva las mismas variables y cuenta hasta
el apagado. [comun.sh](../../deploy/nube/scripts/comun.sh) restringe la
región a la de las tres zonas y de los valores de los charts.

1. Prepara ECR inmutable, EKS con seis t3a.xlarge bajo demanda (dos por
   zona en promedio), red pública sin NAT, VPC CNI, EBS CSI con gp3 cifrado,
   Pod Identity Agent y Metrics Server. La capacidad extra permite drenar
   un nodo. Verifica cuotas, disponibilidad zonal y coste antes de empezar.
   Se puede repetir sobre el clúster creado por el script. No migra grupos
   ni complementos de un clúster antiguo.
2. Configura OIDC para main con el nombre del repo y el formato con IDs,
   el secreto `AWS_ROLE_ARN` y las variables de región y clúster en GitHub.
   Si faltan las imágenes promovidas, lanza `desplegar.yml` y espera hasta
   20 minutos. El primer push previo a configurar OIDC puede fallar.
3. Prepara buckets privados `<cluster>-loki-<cuenta>` y
   `<cluster>-velero-<cuenta>` y asocia los roles `loki-<cluster>`
   y `velero-<cluster>` a `monitoring/loki` y `velero/velero`.
   Rechaza buckets existentes sin la etiqueta de sesión.
4. Helm instala o actualiza kube-prometheus-stack, Loki, Alloy, Velero y
   Argo CD. El script genera el Secret de Grafana una vez, exige las CRD
   de monitor y reglas establecidas y comprueba el almacenamiento Velero
   antes de entregar la raíz a Argo. Repite el script para actualizar
   esos charts o sus valores. Argo es el único que reconcilia los
   manifiestos permanentes del servicio y los paneles y reglas adicionales.

## Verificar y medir

```bash
kubectl get nodes -L topology.kubernetes.io/zone
kubectl top nodes
kubectl -n argocd get applications.argoproj.io
kubectl -n filtros get pods,hpa,pdb,pvc,servicemonitor,prometheusrule -o wide
kubectl -n monitoring get pods,pvc,prometheusrule
kubectl -n velero get backupstoragelocations.velero.io,schedules.velero.io
gh workflow run medir.yml --ref main --repo Slylem0/infra-filtros-mejorado
```

Espera tres Applications Synced, al menos tres trabajadores disponibles,
muestras de CPU en el HPA y almacenamiento Velero Available. El PVC
`datos` puede estar Pending y la hija filtros Progressing hasta que el
primer Job elija zona. Revisa el resumen de **Medir lote**, el PVC Bound,
el target trabajador UP y los paneles de [Grafana](02-observabilidad.md).
La cifra de réplicas corresponde al comienzo del lote.

Cada push ordinario a main publica trabajador y despachador con el SHA
y el generador con `lote-<SHA>`. El bot actualiza la imagen en
`deploy/nube/kustomization.yaml` con un commit `[skip ci]`. Usa push
normal. Si main avanzó, prevalece el nuevo commit y hay que comprobar su
publicación. Para reintentar ejecuta desplegar desde la última main.
Argo sigue main, excluye las réplicas del [HPA](01-alta-disponibilidad.md)
y nunca recorre la base separada de medición. El flujo manual espera la
imagen de Git y el rollout antes de crear el Job con las otras dos imágenes
del mismo SHA. El grupo de concurrencia evita promociones durante el lote.
El rol de GitHub puede crear Jobs en filtros y consultar su ejecución.
Protege main y revisa el código de los Jobs.

## Demostrar resiliencia y restaurar

En un entorno desechable, sin lotes activos, elige un nodo con trabajador
y capacidad libre en la misma zona para reubicar pods con EBS. El drenaje
descarta los emptyDir del nodo. La prueba de Velero borra y recupera un
namespace temporal y compara una marca en disco.

```bash
kubectl -n filtros get pods -l app.kubernetes.io/name=trabajador -o wide
read -rp 'Nodo que se puede drenar: ' nodo
deploy/plataforma/caos/probar.sh "$contexto" "$nodo"
deploy/plataforma/velero/probar.sh "$contexto"
```

Confirma tres pods listos fuera del nodo, el uncordon y el mensaje de
restauración verificada. Consulta [respaldos y ensayos](03-respaldos-gitops.md)
antes de restaurar datos reales.

## Apagar

```bash
deploy/plataforma/apagar.sh --yes
# Para eliminar también ambos buckets, todas sus versiones y sus marcadores
deploy/plataforma/apagar.sh --yes --borrar-buckets
```

Ambas variantes destruyen EKS, los balanceadores de su VPC dedicada y
los discos de sesión. Elige una. Revisa el código de salida, las pilas,
EC2, EBS y las listas de ELB clásicos, ELBv2 y NAT de esa VPC. Si EKS
ya había desaparecido, verifica manualmente la red de la sesión anterior.
Ante un fallo revisa CloudFormation y repite tras corregirlo.

**Pueden quedar cargos** por S3, ECR e instantáneas EBS. El script lista
snapshots Velero de la cuenta para revisión y conserva IAM y ECR. Borrar
S3 destruye el catálogo de backups y deja las instantáneas. Si no necesitas
los respaldos, elimínalos con Velero y comprueba la eliminación de sus
snapshots antes de apagar. Sin controlador activo el TTL no los limpia.
Comprueba también Billing y recursos ajenos a la sesión.

## Validación sin clúster

Prepara los cinco paquetes locales `nombre-version.tgz` de los instaladores
y la dependencia Python. Desde la raíz puedes ejecutar lo siguiente.

```bash
python -m venv /tmp/filtros-venv
/tmp/filtros-venv/bin/pip install -r trabajador/requirements.txt
/tmp/filtros-venv/bin/python -B -m unittest discover -s trabajador -v
kubectl kustomize deploy/nube > /tmp/nube.yaml
kubectl kustomize deploy/nube/medicion > /tmp/job.yaml
export CHART_DIR=/ruta/absoluta/charts
for modulo in observabilidad velero argocd; do
  deploy/plataforma/"$modulo"/instalar.sh template > "/tmp/$modulo.yaml"
done
shellcheck -x deploy/nube/scripts/*.sh deploy/plataforma/{,*/}*.sh
actionlint
```

[Validar plataforma](../../.github/workflows/validar.yml) añade kubeconform
con esquemas estándar y de CRD y una prueba de salud en kind.
