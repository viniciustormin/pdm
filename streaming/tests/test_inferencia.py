import os
import sys

import pytest
import requests

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from inferencia import (  # noqa: E402
    STATUS_FALHA, STATUS_OK, ClienteAPI, FalhaAPI, inferir_lote, para_ocorrencia)


def linha(uid, **mudancas):
    base = {"unique_key": uid, "event_id": f"e-{uid}", "tipo_crime": "THEFT",
            "local_ocorrencia": "STREET", "distrito_policial": 3,
            "data_hora_local_chicago": "2026-10-13 21:14:05", "eh_domestico": False,
            "teve_jogo": None, "prob_prisao": None}
    base.update(mudancas)
    return base


class Resp:
    def __init__(self, status, corpo=None):
        self.status_code = status
        self._corpo = corpo or {}
        self.text = str(corpo)

    def json(self):
        return self._corpo


class SessaoFalsa:
    """Devolve as respostas da fila, na ordem; uma Exception na fila e levantada."""

    def __init__(self, respostas):
        self.respostas = list(respostas)
        self.chamadas = []

    def post(self, url, json=None, timeout=None):
        self.chamadas.append((url, json))
        r = self.respostas.pop(0)
        if isinstance(r, Exception):
            raise r
        return r(json) if callable(r) else r


def lote_ok(corpo):
    n = len(corpo["ocorrencias"])
    return Resp(200, {"versao_modelo": "v1", "total": n, "latencia_ms": 3.0, "predicoes": [
        {"prob_prisao": 0.1 * (i + 1), "predicao": False, "limiar": 0.5, "teve_jogo": i == 0,
         "teve_jogo_origem": "consultado", "id_janela": None,
         "unique_key": o["unique_key"]} for i, o in enumerate(corpo["ocorrencias"])]})


def cliente(respostas, tentativas=3):
    return ClienteAPI("https://api", sessao=SessaoFalsa(respostas), tentativas=tentativas,
                      dormir=lambda s: None)


def test_payload_segue_o_tratamento_do_treino():
    o = para_ocorrencia(linha("1", local_ocorrencia=None, eh_domestico=None))
    assert o["local_ocorrencia"] == "NAO_INFORMADO"
    assert o["eh_domestico"] is False
    assert o["data_hora_local_chicago"] == "2026-10-13T21:14:05"


def test_lote_anexa_predicao_na_mesma_ordem():
    c = cliente([lote_ok])
    saida = inferir_lote(c, [linha("a"), linha("b"), linha("c")])
    assert [s["unique_key"] for s in saida] == ["a", "b", "c"]
    assert [s["prob_prisao"] for s in saida] == pytest.approx([0.1, 0.2, 0.3])
    assert all(s["_status_inferencia"] == STATUS_OK and s["versao_modelo"] == "v1" for s in saida)
    assert saida[0]["teve_jogo"] is True
    assert len(c.sessao.chamadas) == 1                       # um lote = uma chamada
    assert c.sessao.chamadas[0][0].endswith("/predict/batch")


def test_retry_em_5xx_e_timeout():
    c = cliente([Resp(503), requests.Timeout("lento"), lote_ok])
    saida = inferir_lote(c, [linha("a")])
    assert saida[0]["_status_inferencia"] == STATUS_OK
    assert len(c.sessao.chamadas) == 3


def test_api_fora_nao_perde_evento():
    c = cliente([requests.ConnectionError("fora")] * 3)
    saida = inferir_lote(c, [linha("a"), linha("b")])
    assert len(saida) == 2
    assert all(s["_status_inferencia"] == STATUS_FALHA and s["prob_prisao"] is None for s in saida)
    assert "3 tentativas" in saida[0]["_motivo_inferencia"]
    assert saida[0]["event_id"] == "e-a"                     # o evento original continua inteiro


def test_4xx_nao_repete():
    c = cliente([Resp(400, {"detail": "ruim"})])
    with pytest.raises(FalhaAPI):
        c.prever_lote([para_ocorrencia(linha("a"))])
    assert len(c.sessao.chamadas) == 1


def test_422_no_lote_isola_o_item_ruim():
    def um(corpo):
        if corpo["unique_key"] == "ruim":
            return Resp(422, {"detail": "distrito"})
        return Resp(200, {"prob_prisao": 0.4, "predicao": False, "limiar": 0.5, "teve_jogo": False,
                          "teve_jogo_origem": "consultado", "unique_key": corpo["unique_key"],
                          "versao_modelo": "v1", "latencia_ms": 2.0})
    c = cliente([Resp(422, {"detail": "lote"}), um, um])
    saida = inferir_lote(c, [linha("boa"), linha("ruim")])
    assert saida[0]["_status_inferencia"] == STATUS_OK
    assert saida[1]["_status_inferencia"] == STATUS_FALHA


def test_resposta_com_tamanho_errado_vira_falha():
    c = cliente([Resp(200, {"versao_modelo": "v1", "predicoes": []})])
    saida = inferir_lote(c, [linha("a")])
    assert saida[0]["_status_inferencia"] == STATUS_FALHA
