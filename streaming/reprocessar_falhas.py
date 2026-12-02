"""Reclassifica eventos da tb_crimes_stream que ficaram com _status_inferencia = 'falha_api'.

Executa as mesmas duas consultas que o n8n usa (sql/14_reprocessar_falhas.sql):
14R.1 monta o lote -> POST /predict/batch (com o retry do ClienteAPI) -> 14R.2 grava.
Repete ate nao sobrar pendente (lotes de ate 500).

Uso (Cloud Shell):  python reprocessar_falhas.py [--api_url URL] [--max_lotes 20]
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

from google.cloud import bigquery

from inferencia import ClienteAPI
from pipeline import API_URL, PROJETO

SQL = Path(__file__).resolve().parent.parent / "sql" / "14_reprocessar_falhas.sql"


def consultas() -> tuple[str, str]:
    texto = SQL.read_text()
    montar = texto[texto.index("-- 14R.1"):texto.index("-- 14R.2")]
    gravar = texto[texto.index("-- 14R.2"):]
    return montar, gravar


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--api_url", default=API_URL)
    ap.add_argument("--max_lotes", type=int, default=20)
    args = ap.parse_args(argv)

    bq = bigquery.Client(project=PROJETO)
    cliente = ClienteAPI(args.api_url, timeout=30.0)  # 30 s: a 1a chamada pode pegar cold start
    sql_montar, sql_gravar = consultas()
    total = 0
    for _ in range(args.max_lotes):
        linha = next(iter(bq.query(sql_montar).result()))
        if not linha.pendentes:
            break
        corpo = json.loads(linha.corpo)
        resposta = cliente._post("/predict/batch", corpo)
        job = bq.query(sql_gravar, job_config=bigquery.QueryJobConfig(query_parameters=[
            bigquery.ScalarQueryParameter("resposta", "STRING", json.dumps(resposta))]))
        job.result()
        total += job.num_dml_affected_rows or 0
        print(f"lote: {len(corpo['ocorrencias'])} enviados, {job.num_dml_affected_rows} atualizados"
              f" (pendentes antes: {linha.pendentes})")
        if linha.pendentes <= len(corpo["ocorrencias"]):
            break
    print(f"reprocessados: {total}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
