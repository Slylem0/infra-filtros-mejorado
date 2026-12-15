"""Comprueba los contratos de GitOps y Prometheus sobre los YAML de CI."""
import json
import re
from pathlib import Path

import yaml

from trabajador.servidor import Metricas

base = list(yaml.safe_load_all(Path("nube.yaml").read_text()))
assert all(obj["kind"] != "Job" for obj in base)
assert yaml.safe_load(Path("job.yaml").read_text())["kind"] == "Job"
deployment, = [obj for obj in base if obj["kind"] == "Deployment"]
assert "replicas" not in deployment["spec"]
base += [yaml.safe_load(path.read_text()) for path in Path().glob("*.yaml")
         if path.name.startswith(("panel-", "salud"))]
monitor, = [obj for obj in base if obj["kind"] == "ServiceMonitor"]
assert monitor["metadata"]["namespace"] == "filtros"
assert monitor["spec"]["endpoints"][0]["path"] == "/metrics"
series = {s.name for familia in Metricas().registro.collect() for s in familia.samples}
consultas = []
for obj in base:
    if obj["kind"] in ("ServiceMonitor", "PrometheusRule"):
        assert obj["metadata"]["labels"]["release"] == "kube-prometheus-stack"
        consultas.append(json.dumps(obj["spec"]))
    if obj["kind"] == "ConfigMap":
        for clave, valor in obj["data"].items():
            if clave.endswith(".json"):
                assert json.loads(valor)["panels"]
                consultas.append(valor)
usadas = set(re.findall(r"\btrabajador_\w+", " ".join(consultas)))
assert usadas and usadas <= series, usadas - series
