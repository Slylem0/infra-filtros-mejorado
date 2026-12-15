# Observabilidad y salud en EKS

El [instalador](../../deploy/plataforma/observabilidad/instalar.sh) usa el namespace
`monitoring`. Las versiones de los charts fijan también las etiquetas de sus
imágenes y dependencias. En Loki se fija la imagen explícitamente.

| Release | Chart | Función |
|---|---|---|
| kube-prometheus-stack | prometheus-community/kube-prometheus-stack 96.2.2 | Prometheus, Alertmanager, Grafana, node-exporter y kube-state-metrics |
| loki | grafana/loki 7.7.0 | Loki 3.6.20 SingleBinary con TSDB v13 y S3 |
| alloy | grafana/alloy 1.17.0 | DaemonSet de logs por nodo |

Prometheus mantiene dos réplicas en nodos distintos, cada una con 20 GiB
y retención de siete días o 16 GB, lo que ocurra primero. Alertmanager tiene
dos réplicas y requiere configurar un receptor para enviar avisos externos.
EKS administra etcd, scheduler y controller manager, por lo que se desactiva
su recolección directa.

Loki usa un PVC de 10 GiB y conserva siete días en S3 mediante el compactador.
Loki y Grafana tienen una sola réplica. Durante un reinicio pueden interrumpirse
las consultas o la ingesta. Grafana recupera los paneles y fuentes declarados
en Git al recrearse. Los cambios manuales en su base efímera se pierden.

## Validación local

Desde la raíz, con Bash, Helm, ShellCheck y jq. Para trabajar sin red,
prepara previamente los tres paquetes de la tabla en un directorio absoluto
con el formato `nombre-version.tgz`. Sin CHART_DIR, Helm descarga los charts.
El modo de renderizado omite kubectl y la creación del Secret.

```bash
cd deploy/plataforma/observabilidad
export CHART_DIR=/ruta/absoluta/charts
LOKI_BUCKET=prueba-local ./instalar.sh --render > /tmp/observabilidad.yaml
shellcheck instalar.sh
for archivo in recursos/panel-*.yaml; do
  sed '1,/\.json: |$/d' "$archivo" | jq -e '.uid and (.panels | length > 0)'
done
```

Kubeconform no estaba instalado durante la validación. Para usarlo con los
recursos de monitoring.coreos.com se necesitan los esquemas de sus CRD.

## Preparación en EKS

1. Reservar al menos dos nodos Linux programables, capacidad adicional al
   lote y una StorageClass predeterminada con EBS CSI. Prever 50 GiB en PVC.
2. Crear un bucket privado dedicado a Loki en us-east-1. Usar un nombre
   sin puntos. Si tiene versionado, definir la expiración de versiones
   anteriores según la política de conservación.
3. Instalar el agente EKS Pod Identity. Crear un rol de nombre configurable
   en infraestructura que confíe en `pods.eks.amazonaws.com` para
   `sts:AssumeRole` y `sts:TagSession`. Limitar `s3:ListBucket` al bucket
   y `s3:GetObject`, `s3:PutObject` y `s3:DeleteObject` a sus objetos.
   Si se usa una clave KMS propia, habilitar también el acceso correspondiente.
4. Asociar el ARN elegido al clúster, namespace `monitoring` y cuenta
   `LOKI_SA` (por defecto `loki`) mediante EKS Pod Identity antes del arranque.
   El ARN se configura en esa asociación externa. Helm solo necesita el nombre
   de la cuenta. Si cambia la cuenta, actualizar también la asociación.
5. Restringir el acceso interno a Loki a los clientes autorizados mediante
   políticas de red del clúster. La API funciona sin autenticación en modo
   de un solo inquilino. No publicar los servicios.

## Instalación y acceso

Solo en una sesión autorizada con el contexto de EKS seleccionado, desde
la raíz, con Helm, kubectl y OpenSSL. Sustituir los valores por los de
infraestructura. Omitir CHART_DIR para usar los repositorios remotos.

```bash
export LOKI_BUCKET=nombre-del-bucket
export LOKI_SA=loki
deploy/plataforma/observabilidad/instalar.sh
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
```

Abrir http://127.0.0.1:3000 con el usuario `admin`. Consultar la contraseña
en otra terminal privada y evitar que quede en registros de CI.

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
echo
```

El instalador genera la contraseña una vez y conserva el Secret en ejecuciones
posteriores. Instala primero el operador y sus CRD y luego aplica los recursos
de `recursos/`. Para GitOps, mantener ese orden y un único responsable por
release. El Secret y la asociación deben existir antes de sincronizar.

## Comprobaciones después del despliegue

- En **Salud del clúster**, comprobar nodos, pods activos sin preparar,
  reinicios, CPU y memoria. En Prometheus revisar el grupo `salud.cluster`.
  Avisa por nodo sin preparar o CrashLoopBackOff durante 5 minutos, pod
  pendiente durante 10 minutos, disco de escritura por encima del 85 %
  o PVC con menos del 10 % libre durante 10 minutos. La alerta de PVC
  depende de las estadísticas del kubelet para volúmenes montados.
- En **Servicio de filtros**, ejecutar un lote y comprobar p50, p95,
  imágenes/s, solicitudes/s, errores/s, solicitudes en vuelo y réplicas.
  El ServiceMonitor consulta cada 15 segundos `/metrics` del puerto `http`
  del Service con `app.kubernetes.io/name=trabajador` en `filtros`.
  Evitar duplicar este monitor en la aplicación. El panel espera
  `trabajador_latencia_segundos_bucket` con etiqueta `le`,
  `trabajador_imagenes_total`, `trabajador_solicitudes_total`,
  `trabajador_errores_total` y `trabajador_en_vuelo`. Si el endpoint
  falta, el destino aparecerá caído. El panel HPA requiere un autoscaler
  en `filtros` y muestra cada uno por nombre.
- En **Logs de filtros**, buscar `{namespace="filtros"}`. Alloy sigue
  los logs de contenedores por la API de Kubernetes, limitado a su nodo.
  Conserva texto plano y JSON, y extrae `level` o `nivel` como etiqueta
  `level`. Para inspeccionar otros campos usar `| json` en Explore.
  Verificar también la escritura en S3 y la ausencia de errores de permisos.
