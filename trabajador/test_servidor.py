import io
import json
import threading
import unittest
from contextlib import redirect_stdout
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

from prometheus_client.parser import text_string_to_metric_families

if __package__:
    from . import servidor
else:
    import servidor


class PruebasHTTP(unittest.TestCase):
    def setUp(self):
        self.logs = self.enterContext(redirect_stdout(io.StringIO()))
        self.http = self.enterContext(servidor.Servidor(("127.0.0.1", 0)))
        hilo = threading.Thread(target=self.http.serve_forever, args=(0.01,))
        hilo.start()
        self.addCleanup(hilo.join)
        self.addCleanup(self.http.shutdown)

    def pedir(self, ruta, cuerpo=None, estado=200):
        cliente = HTTPConnection(*self.http.server_address, timeout=4)
        try:
            cliente.request("GET" if cuerpo is None else "POST", ruta, cuerpo, headers={"Connection": "close"})
            r = cliente.getresponse()
            self.assertEqual(r.status, estado)
            # El servidor registra métricas en finally después de enviar el cuerpo.
            datos = r.read()
            if cliente.sock is not None:
                self.assertEqual(cliente.sock.recv(1), b"")
            return datos, r.getheader("X-Request-ID")
        finally:
            cliente.close()

    def metricas(self):
        datos, _ = self.pedir("/metrics")
        return {(s.name, tuple(s.labels.values())): s.value
                for familia in text_string_to_metric_families(datos.decode())
                for s in familia.samples}

    def test_salud(self):
        self.pedir("/healthz")
        for listo in (True, False):
            with patch.object(servidor, "motor_responde", return_value=listo):
                self.pedir("/readyz", estado=200 if listo else 503)
        self.assertEqual(self.metricas()["trabajador_solicitudes_total", ()], 0)

    def test_procesamiento(self):
        def motor(args, **kwargs):
            self.assertEqual(self.metricas()["trabajador_en_vuelo", ()], 1)
            Path(args[-1]).write_bytes(b"resultado")
            return servidor.subprocess.CompletedProcess(args, 0, stderr=b"")

        with patch.object(servidor.subprocess, "run", side_effect=motor):
            datos, identificador = self.pedir("/procesar?filtros=gris", b"imagen")
        self.assertEqual(datos, b"resultado")
        self.pedir("/procesar", b"x", 400)
        with patch.object(servidor, "MOTOR", "/no/existe"):
            self.pedir("/procesar?filtros=gris", b"x", 500)
        m = self.metricas()
        self.assertEqual(m["trabajador_en_vuelo", ()], 0)
        self.assertEqual(m["trabajador_solicitudes_total", ()], 3)
        self.assertEqual(m["trabajador_latencia_seconds_bucket", ("+Inf",)], 3)
        self.assertEqual(m["trabajador_imagenes_total", ()], 1)
        for clase in ("4xx", "5xx"):
            self.assertEqual(m["trabajador_errores_total", (clase,)], 1)
        logs = [json.loads(linea) for linea in self.logs.getvalue().splitlines()]
        registro = next(r for r in logs if r["id_solicitud"] == identificador)
        self.assertEqual(registro["ruta"], "/procesar")
        self.assertEqual(registro["nivel"], "info")
        self.assertGreater(registro["duracion_ms"], 0)
