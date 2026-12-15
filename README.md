# Procesamiento de imágenes por lotes

El despachador lee el lote y reparte las imágenes entre varios trabajadores
por HTTP. Cada trabajador ejecuta el motor en C++ con OpenMP y devuelve la
imagen procesada. El despachador guarda las salidas y registra el tiempo del lote.

El [informe](docs/README.md) reúne la arquitectura, las mediciones del motor,
el despliegue y las conclusiones.

## Integrantes

| Nombre completo | Código | Correo institucional |
|---|---|---|
| Pablo Nicolás Marín González | 2459440 | pablo.nicolas.marin@correounivalle.edu.co |
| Kevin Steven Rico González | 2411024 | kevin.rico@correounivalle.edu.co |
| María Fernanda Betancourt | 202459510 | maria.fernanda.betancourt@correounivalle.edu.co |

## Qué trae el repositorio

```
motor/            el motor en C++ con OpenMP
  src/            lectura y escritura de PPM y PGM, y los filtros
  tests/          pruebas de corrección y el comparador byte a byte
  bench/          arnés de medición y generador de la imagen de medición
trabajador/       capa HTTP sobre el motor
despachador/      reparto del lote
mediciones/       las tablas que alimentan el informe
deploy/local/     el servicio completo con Docker Compose
deploy/nube/      manifiestos y scripts del despliegue en AWS EKS
docs/             el informe, en cuatro archivos más el índice
```

## Correr el servicio completo en local

Con Docker y Docker Compose, desde la raíz del repositorio, ejecuta lo siguiente.
Compose construye las imágenes y compila el motor dentro de los contenedores.

```sh
cd deploy/local
docker compose up --build --scale trabajador=4
```

1. `lote-init` prepara 64 imágenes PPM de 1024 × 1024 en el volumen `lote`.
   Si el lote está completo, lo reutiliza. En cada corrida vacía `/datos/salida`.
2. Arrancan cuatro réplicas de `trabajador`, cada una con dos hilos de OpenMP
   por defecto. Compose comprueba que respondan en `/readyz`.
3. Cuando termina `lote-init` y los trabajadores están listos, el `despachador`
   procesa el lote con ocho peticiones simultáneas por defecto. Guarda los PGM
   en `/datos/salida` del volumen, imprime la medición y agrega una fila a
   [`mediciones/servicio.csv`](mediciones/servicio.csv).

Espera a que termine el despachador. Los trabajadores siguen activos. Pulsa
`Ctrl+C` y ejecuta `docker compose down` desde `deploy/local/` para retirar los
contenedores y conservar el volumen.

Si cambias el número de réplicas, asigna a `TRABAJADORES` el mismo valor que
a `--scale trabajador` para que la medición indique el número correcto.
La [guía local](deploy/local/README.md) explica cómo consultar las salidas y
ajustar la concurrencia y los filtros.

## Despliegue en la nube

La [guía de la plataforma](docs/plataforma/README.md) y los [manifiestos](deploy/nube/) corresponden al
despliegue en AWS con Amazon EKS en la región `us-east-1`.

## Filtros del motor

La cadena predeterminada del servicio es `gris,gaussiano,sobel,otsu`. Convierte
la imagen de color a escala de grises, la suaviza con un gaussiano separable,
detecta bordes con Sobel y calcula el umbral de Otsu a partir del histograma
de la salida de Sobel. El resultado es un PGM con valores 0 y 255.

El motor también admite el desenfoque de caja de 3 × 3 (`caja`). Los cinco
filtros tienen una versión secuencial y otra paralela. La ecualización del
histograma está implementada como función aparte en
[`filtros.cpp`](motor/src/filtros.cpp) y queda fuera de la cadena del servicio.

Antes de aplicar los filtros, el motor comprueba los canales de toda la cadena.
`gris` recibe tres canales y entrega uno. `sobel` y `otsu` requieren un canal.
`caja` y `gaussiano` conservan los canales de la entrada, uno o tres.

## Compilar y probar el motor por separado

Desde la raíz del repositorio, con Make, Bash y g++ con soporte para C++17
y OpenMP, ejecuta los siguientes comandos. El primer ejemplo procesa la cadena
del servicio en paralelo. El segundo aplica dos veces el filtro de caja en
modo secuencial.

```sh
cd motor
make
./motor gris,gaussiano,sobel,otsu tests/datos/entrada.ppm /tmp/salida.pgm
./motor caja,caja tests/datos/entrada.ppm /tmp/suave.ppm --secuencial
make pruebas
```

Las [pruebas de corrección](docs/02-motor.md#pruebas-de-corrección) contrastan
las salidas con imágenes esperadas, verifican los contadores del histograma
y comparan byte a byte los resultados secuenciales y paralelos. También
comprueban que el motor rechace cadenas incompatibles.

## Medir el motor

Desde `motor/`, después de compilar, genera la imagen de medición y ejecuta
la cadena completa con un hilo.

```sh
./generar /tmp/medicion.ppm 4096 4096
OMP_NUM_THREADS=1 ./arnes cadena /tmp/medicion.ppm 5 --encabezado
```

El arnés cronometra el procesamiento con la imagen ya en memoria. Escribe una
fila por repetición y descarta la primera corrida al calcular la mediana.

Para medir filtros por separado con 1, 2, 4 y 8 hilos, usa el siguiente
comando desde el mismo directorio. **El script reemplaza
[`mediciones/motor.csv`](mediciones/motor.csv)** con los resultados de los
filtros indicados.

```sh
bash bench/medir.sh /tmp/medicion.ppm gris caja
```

## Convenciones de cálculo

- En los bordes se repite el píxel más cercano.
- Las sumas ponderadas se acumulan en `double`. El resultado se redondea al
  entero más cercano, con empate hacia arriba y saturación entre 0 y 255.
- Cada hilo acumula su histograma en contadores enteros. La suma de estos
  contadores da el mismo resultado en cualquier orden.
