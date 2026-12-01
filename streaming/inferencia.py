"""Inferencia em tempo real: cliente da API de predicao (Cloud Run) usado pelo Dataflow.

Sem dependencia do Beam, para poder ser testado isoladamente (tests/test_inferencia.py).

Contrato com a API (api/app/schemas.py):
  POST {api_url}/predict/batch   {"ocorrencias": [Ocorrencia, ...]}   ate 500 itens
  -> {"versao_modelo", "total", "latencia_ms", "predicoes": [Predicao, ...]}  (mesma ordem)
  POST {api_url}/predict          Ocorrencia -> Predicao + versao_modelo

Decisoes:
  * Lote, e nao uma requisicao por evento: o custo de uma chamada HTTP (rede + TLS) e
    pago uma vez para ate 100 eventos.
  * Uma requests.Session por worker: reaproveita a conexao entre lotes.
  * Retry com backoff exponencial so para o que pode passar sozinho (rede, timeout,
    429 e 5xx). 4xx e erro do pedido: repetir igual nao adianta.
  * 422 num lote (um item invalido derruba o lote inteiro no Pydantic): cai para
    chamadas individuais, para que so o item ruim fique sem predicao.
  * Se a API nao responder, o evento NAO e descartado: segue com prob_prisao nulo e
    _status_inferencia = 'falha_api'.
"""
from __future__ import annotations

import time
from datetime import datetime, timezone

import requests

STATUS_OK = "ok"
STATUS_FALHA = "falha_api"
STATUS_RETENTAVEIS = {429, 500, 502, 503, 504}

# Mesmo tratamento da gold_treino_prisao (sql/modelo_02_gold_treino_prisao.sql):
# local vazio vira 'NAO_INFORMADO' e domestico nulo vira False. Assim o modelo recebe
# na producao exatamente o que viu no treino (sem training-serving skew).
LOCAL_NAO_INFORMADO = "NAO_INFORMADO"


class FalhaAPI(Exception):
    def __init__(self, motivo: str, status: int | None = None):
        super().__init__(motivo)
        self.motivo = motivo
        self.status = status


def para_ocorrencia(linha: dict) -> dict:
    """Linha da tb_crimes_stream -> corpo de uma Ocorrencia da API."""
    return {
        "unique_key": linha["unique_key"],
        "tipo_crime": linha["tipo_crime"],
        "local_ocorrencia": linha.get("local_ocorrencia") or LOCAL_NAO_INFORMADO,
        "distrito_policial": linha["distrito_policial"],
        # a stream grava "AAAA-MM-DD HH:MM:SS"; a API recebe ISO, hora de parede de Chicago
        "data_hora_local_chicago": linha["data_hora_local_chicago"].replace(" ", "T"),
        "eh_domestico": bool(linha.get("eh_domestico")),
    }


class ClienteAPI:
    def __init__(self, url: str, timeout: float = 10.0, tentativas: int = 3,
                 espera_base: float = 0.5, sessao: requests.Session | None = None,
                 dormir=time.sleep):
        self.url = url.rstrip("/")
        self.timeout = timeout
        self.tentativas = tentativas
        self.espera_base = espera_base
        self.sessao = sessao or requests.Session()
        self._dormir = dormir

    def _post(self, rota: str, corpo: dict) -> dict:
        ultimo = "sem tentativa"
        for tentativa in range(1, self.tentativas + 1):
            try:
                resp = self.sessao.post(f"{self.url}{rota}", json=corpo, timeout=self.timeout)
            except (requests.ConnectionError, requests.Timeout) as exc:
                ultimo = f"{type(exc).__name__}: {exc}"
            else:
                if resp.status_code == 200:
                    return resp.json()
                if resp.status_code not in STATUS_RETENTAVEIS:
                    raise FalhaAPI(f"HTTP {resp.status_code}: {resp.text[:200]}", resp.status_code)
                ultimo = f"HTTP {resp.status_code}"
            if tentativa < self.tentativas:
                self._dormir(self.espera_base * 2 ** (tentativa - 1))
        raise FalhaAPI(f"{self.tentativas} tentativas sem sucesso ({ultimo})")

    def prever_lote(self, ocorrencias: list[dict]) -> tuple[list[dict], str]:
        resposta = self._post("/predict/batch", {"ocorrencias": ocorrencias})
        predicoes = resposta["predicoes"]
        if len(predicoes) != len(ocorrencias):
            raise FalhaAPI(f"API devolveu {len(predicoes)} predicoes para {len(ocorrencias)} itens")
        return predicoes, resposta["versao_modelo"]

    def prever_um(self, ocorrencia: dict) -> tuple[dict, str]:
        resposta = self._post("/predict", ocorrencia)
        return resposta, resposta["versao_modelo"]


def _enriquecer(linha: dict, predicao: dict | None, versao: str | None,
                latencia_ms: float | None, agora: datetime, motivo: str | None = None) -> dict:
    saida = dict(linha)
    saida["_inferido_em"] = agora.isoformat()
    saida["latencia_api_ms"] = round(latencia_ms, 3) if latencia_ms is not None else None
    if predicao is None:
        saida.update(prob_prisao=None, predicao=None, versao_modelo=None,
                     _status_inferencia=STATUS_FALHA, _motivo_inferencia=(motivo or "")[:300])
    else:
        saida.update(prob_prisao=predicao["prob_prisao"], predicao=predicao["predicao"],
                     teve_jogo=predicao["teve_jogo"], versao_modelo=versao,
                     _status_inferencia=STATUS_OK, _motivo_inferencia=None)
    return saida


def inferir_lote(cliente: ClienteAPI, linhas: list[dict], relogio=time.perf_counter) -> list[dict]:
    """Classifica um lote de linhas limpas. Sempre devolve uma linha por entrada."""
    if not linhas:
        return []
    ocorrencias = [para_ocorrencia(l) for l in linhas]
    t0 = relogio()
    try:
        predicoes, versao = cliente.prever_lote(ocorrencias)
        latencia = (relogio() - t0) * 1000
        agora = datetime.now(timezone.utc)
        return [_enriquecer(l, p, versao, latencia, agora) for l, p in zip(linhas, predicoes)]
    except FalhaAPI as exc:
        if exc.status == 422 and len(linhas) > 1:
            return [_inferir_um(cliente, l, o, relogio) for l, o in zip(linhas, ocorrencias)]
        agora = datetime.now(timezone.utc)
        return [_enriquecer(l, None, None, None, agora, exc.motivo) for l in linhas]


def _inferir_um(cliente: ClienteAPI, linha: dict, ocorrencia: dict, relogio) -> dict:
    t0 = relogio()
    try:
        predicao, versao = cliente.prever_um(ocorrencia)
        return _enriquecer(linha, predicao, versao, (relogio() - t0) * 1000,
                           datetime.now(timezone.utc))
    except FalhaAPI as exc:
        return _enriquecer(linha, None, None, None, datetime.now(timezone.utc), exc.motivo)
