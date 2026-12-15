# Arquitectura del servicio

Este documento describe cómo se organiza el servicio de filtros de imagen: sus
componentes, su interacción y el contrato HTTP del trabajador. Cubre el
enunciado §10.2.1.

## Componentes

El servicio tiene tres componentes. Ninguno guarda estado entre peticiones,
salvo el volumen que contiene el lote.

- **Trabajador.** Servidor HTTP en Python con solo la biblioteca estándar
  ([`trabajador/servidor.py`](../trabajador/servidor.py)). Recibe una imagen en
  crudo, la escribe en un archivo temporal, invoca al motor (binario en C++) con
  la cadena de filtros y devuelve el resultado en crudo. Hay N réplicas
  idénticas.
- **Despachador.** Programa de una sola pasada
  ([`despachador/despachador.py`](../despachador/despachador.py)). Lee el lote
  del almacenamiento, envía cada imagen al trabajador con varias peticiones en
  vuelo, escribe las salidas y agrega una fila a la tabla de mediciones.
- **Almacenamiento.** Un volumen con `entrada/` y `salida/`, montado solo por el
  despachador. En Compose es el volumen `lote`; en Kubernetes, el PVC `datos`.
  La tabla de mediciones vive aparte: `mediciones/servicio.csv` en Compose y
  `/datos/servicio.csv` en el clúster.

El despachador es el único cliente del trabajador. El trabajador no lee ni
escribe en el almacenamiento.

## Diagrama de componentes

```mermaid
flowchart LR
    E["Almacenamiento: entrada/"] --> D["Despachador"]
    D -- "POST /procesar" --> S["trabajador:8000"]
    S --> R1["Réplica 1"]
    S --> R2["Réplica 2"]
    S --> RN["Réplica N"]
    R1 -- "imagen resultante" --> D
    R2 -- "imagen resultante" --> D
    RN -- "imagen resultante" --> D
    D --> O["Almacenamiento: salida/"]
    D --> M["Tabla de mediciones"]
```

## Interacción de una petición

```mermaid
sequenceDiagram
    participant D as Despachador
    participant W as Réplica (trabajador:8000)
    D->>W: POST /procesar?filtros=gris,gaussiano,sobel,otsu
    Note over W: escribe la entrada en /tmp y ejecuta el motor
    W-->>D: 200, X-Tiempo-Ms, X-Hilos, imagen en crudo
    Note over D: escribe el resultado en salida/
```

## Contrato HTTP del trabajador

El trabajador escucha en el puerto 8000 (variable `PUERTO`).

| Método y ruta | Uso |
|---|---|
| `POST /procesar?filtros=<lista>` | Procesa una imagen. |
| `GET /healthz` | Liveness. `200` con `ok` si el proceso responde. |
| `GET /readyz` | Readiness. `200` con `listo` si el binario del motor existe y responde. |

`HEAD` se atiende igual que `GET`, sin cuerpo.

Requisitos de la petición `POST /procesar`:

- `filtros` es una lista separada por comas. Los valores admitidos son `gris`,
  `caja`, `gaussiano`, `sobel` y `otsu`. Si se repite el parámetro, las listas
  se concatenan.
- El cuerpo es una imagen PPM (P6) o PGM (P5) binaria, en crudo.
- `Content-Length` es obligatorio. El tamaño máximo es `MAX_CUERPO`
  (64 MiB por defecto).

Cabeceras de la respuesta `200`:

- `Content-Type: application/octet-stream`.
- `X-Tiempo-Ms`: milisegundos de la invocación del motor, con tres decimales.
  Mide desde el arranque del proceso hasta su salida. No incluye escribir la
  entrada ni leer la salida.
- `X-Hilos`: valor de `OMP_NUM_THREADS` si es un entero positivo. Si no, el
  número de CPU visibles.

Códigos de estado que emite el trabajador:

| Código | Cuándo |
|---|---|
| `200` | El motor termina con código 0. |
| `400` | Falta `filtros`; hay un filtro desconocido; `Content-Length` es `0`; el cuerpo trae menos bytes que los declarados; o el motor sale con código 1 y el mensaje no dice «sin implementar» (imagen ilegible o cadena no aplicable). |
| `404` | `POST` a una ruta distinta de `/procesar`, o `GET` a una ruta distinta de `/healthz` y `/readyz`. |
| `411` | Falta `Content-Length` o no es un entero no negativo. |
| `413` | `Content-Length` supera `MAX_CUERPO`. |
| `500` | El motor no se pudo lanzar (`OSError`), o terminó con un código distinto de 0 y 1. |
| `501` | El motor sale con código 1 y su mensaje contiene «sin implementar» (ningún filtro actual lo produce), o el método no es `GET`, `HEAD` ni `POST`. |
| `503` | Solo en `/readyz`: el binario no existe, no es ejecutable, no responde en 2 s o su salida no es la esperada. |
| `504` | El motor supera `TIEMPO_LIMITE` (120 s por defecto). |

Los errores devuelven texto plano con el motivo. Si el cuerpo no se llegó a
leer, la conexión se cierra.

## Reparto de trabajo del despachador

- **Una sola dirección.** El despachador envía todo a `URL_TRABAJADOR`, por
  defecto `http://trabajador:8000`. No conoce el número de réplicas.
- **Resolución del nombre.** En Compose, el DNS de la red interna reparte las
  peticiones entre las réplicas del servicio `trabajador`. En Kubernetes,
  `trabajador` resuelve al Service `ClusterIP` de
  [`trabajador-service.yaml`](../deploy/nube/trabajador-service.yaml), en el
  puerto 8000.
- **Concurrencia.** `ThreadPoolExecutor` con `CONCURRENCIA` hilos (8 por
  defecto) y `pool.map` sobre los nombres de las imágenes ordenados.
- **Conexión nueva por petición.** Cada envío abre un `http.client.HTTPConnection`
  propio y pide `Connection: close`. El Service de Kubernetes balancea por
  conexión, no por petición. Con una conexión persistente por hilo, cada hilo
  quedaría fijado a una réplica durante todo el lote.
- **Tiempo límite.** `TIEMPO_PETICION` (120 s por defecto) por petición.
- **Reintentos.** Solo se reintentan los códigos `502`, `503` y `504`, y los
  fallos de conexión (`OSError` y `HTTPException`). `REINTENTOS` vale 2 por
  defecto, es decir, hasta tres envíos. Espera 0,5 s, 1 s y 1,5 s tras el
  primer, segundo y tercer fallo. Un
  `400`, `404`, `411`, `413`, `500` o `501` no se reintenta: daría la misma
  respuesta.
- **Fallo.** Si una imagen falla de forma definitiva, el despachador escribe
  `FALLA` en el error estándar, termina con código 1 y no agrega ninguna fila a
  la tabla de mediciones.

## Formato de la imagen: en crudo y no en base64

El cuerpo viaja tal cual está en el archivo. No se codifica en base64, por tres
razones:

- Base64 representa cada 3 bytes con 4 caracteres, así que añade un tercio más.
  Una PPM de 1024×1024 tiene 1024 × 1024 × 3 = 3 145 728 bytes de píxeles, más
  una cabecera de pocos bytes. En base64 ocupa unos 4 194 304 caracteres, es
  decir, unos 4,19 MB.
- Codificar y decodificar cuesta CPU en cada petición. En el trabajador, esa CPU
  sale del mismo contenedor cuyo límite es el de los hilos del motor.
- El motor trabaja sobre archivos. El trabajador escribe el cuerpo tal cual en
  `/tmp` y no necesita un paso de decodificación.

## Almacenamiento: quién lo monta

- **Solo el despachador monta el volumen.** Es `lote:/datos` en Compose y el PVC
  `datos` en el Job. Los trabajadores no montan ningún volumen de datos.
- **Trabajadores sin estado compartido.** Cualquier réplica puede atender
  cualquier petición. Añadir réplicas no exige coordinación ni sincronizar
  archivos.
- **Temporales en `/tmp` propio.** El trabajador crea un directorio temporal en
  `/tmp` por petición y lo borra al terminar. En Compose es un `tmpfs` de 128 MiB;
  en Kubernetes, un `emptyDir` de 128 Mi por réplica.
- **PVC `ReadWriteOnce`.** El accessMode de
  [`datos-pvc.yaml`](../deploy/nube/datos-pvc.yaml) es `ReadWriteOnce`: el
  volumen se monta en lectura y escritura desde un solo nodo. Esto no limita el
  servicio, porque solo el Job monta el PVC. Los trabajadores no lo montan, así
  que se reparten entre nodos (`topologySpreadConstraints` con
  `whenUnsatisfiable: ScheduleAnyway`) sin afectarlo.
- **Compose.** `lote-init` también monta `lote` y `mediciones`, pero solo para
  preparar el lote. Termina antes de que arranque el despachador.

## Comparación de los dos despliegues

| Aspecto | Compose ([`docker-compose.yml`](../deploy/local/docker-compose.yml)) | Kubernetes ([`deploy/nube/`](../deploy/nube/)) |
|---|---|---|
| Dirección del trabajador | DNS de Compose: `trabajador:8000` | Service `ClusterIP` `trabajador:8000` |
| Número de réplicas | `--scale trabajador=N` | HPA de 3 a 9 |
| Volumen del lote | Volumen `lote` | PVC `datos`, 1 GiB |
| Ejecución del despachador | Servicio `despachador` | Job `despachador` |
| CPU y memoria del trabajador | `cpus: 2`, `mem_limit: 512m` | Requests y limits: 2 CPU y 512Mi |
| Hilos de OpenMP | `OMP_NUM_THREADS: 2` | ConfigMap `filtros-config` |
| Medición | `mediciones/servicio.csv` | `/datos/servicio.csv` y el registro del Job |

El flujo manual asigna `ENTORNO=eks` y registra en `TRABAJADORES` las réplicas disponibles al inicio.
