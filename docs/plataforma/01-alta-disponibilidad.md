# Alta disponibilidad del trabajador

El Service interno `trabajador:8000` envía tráfico a las réplicas listas.
El Deployment arranca con tres. Las sondas de arranque y vida consultan
`/healthz`. La de disponibilidad consulta `/readyz`, que arranca el motor
sin argumentos y comprueba su respuesta de uso. Un fallo devuelve 503
y permite retirar ese pod del Service sin reiniciar un servidor sano.

Cada pod reserva y limita 2 CPU y 512 MiB. Corre con UID 10001, raíz de
solo lectura y 128 MiB de temporales en `/tmp`. Al recibir SIGTERM el
servidor deja de aceptar conexiones y espera los hilos activos. Kubernetes
concede 150 s para cerrar, con 120 s de límite del motor y 15 s de
inactividad de socket por operación. Ajustar el plazo si cambia el motor.

## Capacidad y fallos

- El grupo `calculo` empieza con tres nodos t3a.xlarge en subredes de
  us-east-1a, 1b y 1c. Confirmar disponibilidad del tipo de instancia y
  distribución real en la cuenta. Un grupo multizona puede quedar
  desequilibrado. El planificador limita a uno el desfase entre zonas
  elegibles y prefiere nodos distintos. Si falta capacidad en una zona
  elegible, una réplica puede quedar pendiente.
- El PDB exige dos disponibles en desalojos voluntarios. El rollout
  reemplaza una por vez sin pedir otra máquina. Una caída de nodo o zona
  puede reducir la disponibilidad por debajo del presupuesto.
- El HPA busca un promedio del 70 % de CPU solicitada, entre 3 y 9 pods.
  Metrics Server proporciona las muestras. Un lote de segundos puede
  terminar antes del siguiente ajuste. Solo cabe un trabajador por nodo
  tras las reservas del sistema. El máximo del grupo es nueve, pero
  hace falta aumentar la capacidad manualmente o configurar Cluster
  Autoscaler. Prever también espacio para observabilidad y el Job.
- El Job y su PVC EBS siguen ligados a la zona del volumen. La redundancia
  cubre el servicio HTTP. Recuperar los datos en otra zona requiere un
  procedimiento de restauración aparte.

## Integración en EKS

1. Revisar los complementos de [cluster.yaml](../../deploy/nube/scripts/cluster.yaml)
   para la versión de EKS elegida. EKS selecciona versiones compatibles al
   crear el clúster. Evitar instalaciones duplicadas de Metrics Server.
   En clústeres existentes hay que reconciliar complementos y nodos aparte.
2. Instalar antes las CRD de Prometheus Operator y configurar Prometheus
   para descubrir ServiceMonitor y PrometheusRule en `filtros` con
   `release: kube-prometheus-stack`. Habilitar kube-state-metrics para
   la alerta del Deployment. La política de entrada permite TCP 8000 desde
   el despachador de `filtros` y pods `app.kubernetes.io/name=prometheus`
   de `monitoring`. Ajustar el selector si cambia el namespace. Comprobar
   que VPC CNI aplica la política. El puerto comparte todas las rutas HTTP.
3. Sustituir las etiquetas locales 1.0.0 por las imágenes de ECR del SHA
   publicado, incluida la del trabajador reconstruido. El workflow ya
   sustituye las imágenes y añade el inicializador del lote. Los recursos
   nuevos comparten archivos con Deployment y Service para que la segunda
   fase siga renderizando solo el Job. Revisar permisos del rol de despliegue.
4. Retirar del workflow el ajuste manual de réplicas en producción. Una
   corrida con una réplica entra en conflicto con el mínimo del HPA.
   En Argo CD ignorar `/spec/replicas` del Deployment con
   `RespectIgnoreDifferences=true` y evitar dos escritores del despliegue.
   Separar la ejecución del Job para que su TTL no provoque repeticiones.

## Señales

`GET /metrics` expone solo procesamiento de `POST /procesar`. Cada línea
de acceso en stdout es JSON con nivel, ruta sin consulta, estado, duración
en ms e identificador devuelto en `X-Request-ID`. Usar ese valor para
buscar en Loki sin convertirlo en etiqueta.

| Serie | Interpretación |
|---|---|
| trabajador_solicitudes_total | Solicitudes terminadas |
| trabajador_errores_total | Fallos por clase 4xx o 5xx |
| trabajador_imagenes_total | Respuestas de imagen exitosas |
| trabajador_en_vuelo | Solicitudes en curso |
| trabajador_latencia_seconds | Histograma desde la lectura de cabeceras hasta la respuesta |

Los umbrales iniciales son más del 5 % de fallos 5xx o p95 superior a 2 s
en ventanas de 5 min durante 2 min. La falta de réplicas durante 5 min
es crítica. Calibrar con tráfico sostenido y revisar el estado de los
targets por separado, pues sin muestras no se calcula la tasa.

## Verificación local

Desde la raíz, en un entorno virtual con Python 3.12 y con kubeconform
v0.6.7 en el PATH, ejecutar lo siguiente. Preparar antes la dependencia y
la caché de esquemas si se trabaja sin conexión.

```sh
python -m pip install -r trabajador/requirements.txt
python -B -m unittest discover -s trabajador -v
kubectl kustomize deploy/nube > /tmp/filtros.yaml
kubeconform -strict -summary -ignore-missing-schemas /tmp/filtros.yaml
```

Se esperan nueve recursos válidos y dos omitidos con los esquemas estándar.
Con los esquemas de monitoring.coreos.com/v1 de CRDs-catalog guardados como
`servicemonitor.json` y `prometheusrule.json` en un directorio local,
validar los once con la siguiente variante.

```sh
kubeconform -strict -summary -schema-location default \
  -schema-location './esquemas/{{.ResourceKind}}.json' /tmp/filtros.yaml
```
