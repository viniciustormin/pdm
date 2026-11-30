#!/usr/bin/env python3
"""Teste de carga do POST /predict/batch, no formato que o Dataflow usa.

Manda lotes de N ocorrências (padrão 100, o tamanho combinado com o streaming)
com vários níveis de paralelismo e mede, por nível:
  - requisições ok / com erro (e o código HTTP de cada erro)
  - tempo total por lote no cliente (rede + fila + inferência): mediana, p95, máximo
  - tempo de inferência informado pela API (latencia_ms do corpo)
  - vazão em lotes/s e itens/s

Também confere a resposta: quantidade de predições e ordem dos unique_key.

Só usa a biblioteca padrão do Python — roda com o .venv da api/ ou com `uv run`.

Uso:
  python scripts/teste_carga_batch.py --url https://SUA-URL.run.app
  python scripts/teste_carga_batch.py --url URL --paralelo 1,4,16 --lotes 30 --saida carga.txt
"""
from __future__ import annotations

import argparse
import json
import random
import statistics
import sys
import time
import urllib.error
import urllib.request
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from zoneinfo import ZoneInfo

TIPOS = ["THEFT", "BATTERY", "CRIMINAL DAMAGE", "ASSAULT", "MOTOR VEHICLE THEFT",
         "DECEPTIVE PRACTICE", "OTHER OFFENSE", "BURGLARY", "ROBBERY", "NARCOTICS",
         "WEAPONS VIOLATION", "CRIMINAL TRESPASS"]
LOCAIS = ["STREET", "RESIDENCE", "APARTMENT", "SIDEWALK", "PARKING LOT",
          "SMALL RETAIL STORE", "RESTAURANT", "ALLEY"]


def montar_lote(n: int, prefixo: str, rng: random.Random) -> dict:
    agora = datetime.now(ZoneInfo("America/Chicago")).replace(tzinfo=None, microsecond=0)
    return {
        "ocorrencias": [
            {
                "unique_key": f"{prefixo}-{i}",
                "tipo_crime": rng.choice(TIPOS),
                "local_ocorrencia": rng.choice(LOCAIS),
                "distrito_policial": rng.randint(1, 25),
                "data_hora_local_chicago": agora.isoformat(),
                "eh_domestico": rng.random() < 0.18,
            }
            for i in range(n)
        ]
    }


def enviar(url: str, corpo: dict, timeout: float) -> dict:
    dados = json.dumps(corpo).encode()
    req = urllib.request.Request(
        f"{url}/predict/batch", data=dados, method="POST",
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            resp = json.loads(r.read())
            status = r.status
    except urllib.error.HTTPError as e:
        return {"ok": False, "status": e.code, "ms": (time.perf_counter() - t0) * 1000}
    except Exception as e:  # noqa: BLE001 - timeout, conexão recusada etc.
        return {"ok": False, "status": type(e).__name__, "ms": (time.perf_counter() - t0) * 1000}
    ms = (time.perf_counter() - t0) * 1000

    esperado = [o["unique_key"] for o in corpo["ocorrencias"]]
    recebido = [p.get("unique_key") for p in resp.get("predicoes", [])]
    return {
        "ok": status == 200 and recebido == esperado,
        "status": status if recebido == esperado else "resposta_incoerente",
        "ms": ms,
        "infer_ms": resp.get("latencia_ms"),
    }


def pct(valores: list[float], q: float) -> float:
    v = sorted(valores)
    return v[min(int(len(v) * q), len(v) - 1)]


def rodar_nivel(url, paralelo, lotes, itens, timeout, rng):
    corpos = [montar_lote(itens, f"carga-p{paralelo}-l{j}", rng) for j in range(lotes)]
    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=paralelo) as ex:
        res = list(ex.map(lambda c: enviar(url, c, timeout), corpos))
    parede = time.perf_counter() - t0

    oks = [r for r in res if r["ok"]]
    erros = Counter(str(r["status"]) for r in res if not r["ok"])
    ms = [r["ms"] for r in oks] or [0.0]
    inf = [r["infer_ms"] for r in oks if r.get("infer_ms") is not None] or [0.0]
    return {
        "paralelo": paralelo, "lotes": lotes, "ok": len(oks), "erros": dict(erros),
        "mediana": statistics.median(ms), "p95": pct(ms, 0.95), "max": max(ms),
        "infer_mediana": statistics.median(inf),
        "lotes_s": len(oks) / parede, "itens_s": len(oks) * itens / parede,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--url", required=True, help="URL base da API, sem barra no fim")
    ap.add_argument("--itens", type=int, default=100, help="ocorrências por lote")
    ap.add_argument("--lotes", type=int, default=30, help="lotes por nível de paralelismo")
    ap.add_argument("--paralelo", default="1,4,16", help="níveis, separados por vírgula")
    ap.add_argument("--timeout", type=float, default=60.0)
    ap.add_argument("--saida", help="também grava o relatório neste arquivo")
    a = ap.parse_args()
    url = a.url.rstrip("/")
    rng = random.Random(42)

    linhas: list[str] = []

    def out(s: str = "") -> None:
        print(s, flush=True)
        linhas.append(s)

    out(f"Teste de carga POST /predict/batch — {datetime.now().isoformat(timespec='seconds')}")
    out(f"URL: {url}")
    out(f"{a.itens} itens por lote, {a.lotes} lotes por nível, paralelismo {a.paralelo}")
    out()

    aq = enviar(url, montar_lote(a.itens, "aquecimento", rng), a.timeout)
    out(f"Aquecimento (cold start, fora da medição): {aq['ms']:.0f} ms, status {aq['status']}")
    if not aq["ok"]:
        out("!! o aquecimento falhou — confira a URL e o /health antes de continuar")
        return 1
    out()

    cab = (f"{'paralelo':>8} {'ok':>7} {'mediana':>9} {'p95':>9} {'max':>9} "
           f"{'inferência':>11} {'lotes/s':>8} {'itens/s':>8}  erros")
    out(cab)
    out("-" * len(cab))
    for p in [int(x) for x in a.paralelo.split(",")]:
        r = rodar_nivel(url, p, a.lotes, a.itens, a.timeout, rng)
        out(f"{r['paralelo']:>8} {r['ok']:>3}/{r['lotes']:<3} {r['mediana']:>7.0f}ms "
            f"{r['p95']:>7.0f}ms {r['max']:>7.0f}ms {r['infer_mediana']:>9.1f}ms "
            f"{r['lotes_s']:>8.1f} {r['itens_s']:>8.0f}  {r['erros'] or '-'}")
    out()
    out("mediana/p95/max: tempo por lote no cliente (rede + fila + inferência)")
    out("inferência: latencia_ms devolvida pela API (só o processamento do lote)")

    if a.saida:
        with open(a.saida, "w", encoding="utf-8") as fh:
            fh.write("\n".join(linhas) + "\n")
        print(f"\nrelatório gravado em {a.saida}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
