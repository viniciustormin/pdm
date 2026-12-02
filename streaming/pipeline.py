"""Pipeline de streaming: Pub/Sub -> limpeza -> inferencia na API -> BigQuery (Beam / Dataflow).

    ReadFromPubSub (assinatura crimes-eventos-dataflow)
      -> LimparEvento (DoFn com duas saidas: ok / erro)
          ok   -> BatchElements (lotes de 50-100 eventos ou 2 s, o que vier antes)
               -> ChamarAPI: POST /predict/batch no Cloud Run, anexa prob_prisao ao evento
               -> tb_crimes_stream   (evento + predicao; se a API falhar, grava com
                                      _status_inferencia='falha_api' e nada se perde)
          ok   -> janela fixa de 60 s -> contagem por (distrito, tipo) -> tb_crimes_stream_agg_1min
          erro -> tb_crimes_stream_erros   (dead-letter: nenhum evento some)

Execucao local:  python pipeline.py --runner DirectRunner  ...
Dataflow:        bash run_dataflow.sh
"""
import argparse
import logging

import apache_beam as beam
from apache_beam import window
from apache_beam.metrics import Metrics
from apache_beam.options.pipeline_options import (GoogleCloudOptions, PipelineOptions,
                                                       StandardOptions)

from inferencia import STATUS_OK, ClienteAPI, inferir_lote
from transforms import EventoInvalido, limpar_evento, linha_de_erro

PROJETO = "pdm-crimes-chicago"
DATASET = "crimes_chicago"
API_URL = "https://api-prisao-fhp6gfszha-uc.a.run.app"


class LimparEvento(beam.DoFn):
    """Aplica as regras da silver a cada mensagem. Saida principal: linhas validas;
    saida 'erro': linhas para a tabela de dead-letter."""

    ERRO = "erro"

    def __init__(self, tabela_dim):
        self.tabela_dim = tabela_dim
        self.beat_para_distrito = {}

    def setup(self):
        # Mapa beat -> distrito carregado uma vez por worker (dimensao pequena, ~300 linhas)
        from google.cloud import bigquery
        linhas = bigquery.Client(project=PROJETO).query(
            f"SELECT beat, distrito_policial FROM `{self.tabela_dim}`").result()
        self.beat_para_distrito = {r.beat: r.distrito_policial for r in linhas}
        logging.info("dim_beat_distrito carregada: %s beats", len(self.beat_para_distrito))

    def process(self, mensagem):
        try:
            yield limpar_evento(mensagem, self.beat_para_distrito)
        except EventoInvalido as exc:
            yield beam.pvalue.TaggedOutput(self.ERRO, linha_de_erro(mensagem, str(exc)))


class ChamarAPI(beam.DoFn):
    """Recebe um lote de eventos limpos, classifica na API do Cloud Run e devolve cada
    evento com a predicao anexada. O cliente HTTP (e sua conexao) e criado uma vez por
    worker, no setup, e reaproveitado entre lotes."""

    def __init__(self, api_url, timeout, tentativas):
        self.api_url = api_url
        self.timeout = timeout
        self.tentativas = tentativas
        self.cliente = None
        self.lotes = Metrics.counter("inferencia", "lotes_enviados")
        self.inferidos = Metrics.counter("inferencia", "eventos_inferidos")
        self.falhas = Metrics.counter("inferencia", "eventos_falha_api")
        self.tamanho = Metrics.distribution("inferencia", "tamanho_lote")
        self.latencia = Metrics.distribution("inferencia", "latencia_lote_ms")

    def setup(self):
        self.cliente = ClienteAPI(self.api_url, timeout=self.timeout, tentativas=self.tentativas)

    def teardown(self):
        if self.cliente is not None:
            self.cliente.sessao.close()

    def process(self, lote):
        linhas = inferir_lote(self.cliente, list(lote))
        self.lotes.inc()
        self.tamanho.update(len(linhas))
        for linha in linhas:
            if linha["_status_inferencia"] == STATUS_OK:
                self.inferidos.inc()
                self.latencia.update(int(linha["latencia_api_ms"]))
            else:
                self.falhas.inc()
            yield linha


class FormatarAgregado(beam.DoFn):
    def process(self, elemento, janela=beam.DoFn.WindowParam):
        (distrito, tipo), n = elemento
        yield {
            "janela_inicio": janela.start.to_utc_datetime().isoformat(),
            "distrito_policial": distrito,
            "tipo_crime": tipo,
            "n": n,
        }


def gravar(tabela):
    return beam.io.WriteToBigQuery(
        tabela,
        create_disposition=beam.io.BigQueryDisposition.CREATE_NEVER,   # schema vem do SQL
        write_disposition=beam.io.BigQueryDisposition.WRITE_APPEND,
        method=beam.io.WriteToBigQuery.Method.STREAMING_INSERTS,
    )


def montar(p, args):
    resultado = (
        p
        | "LerPubSub" >> beam.io.ReadFromPubSub(subscription=args.assinatura)
        | "Limpar" >> beam.ParDo(LimparEvento(args.tabela_dim)).with_outputs(
            LimparEvento.ERRO, main="ok")
    )

    (
        resultado.ok
        # max_batch_duration_secs liga o BatchElements com estado: junta eventos de bundles
        # diferentes. Sem isso, no streaming cada bundle tem 1-4 eventos e o "lote" vira
        # quase uma chamada por evento (medido no Dataflow: media 1, maximo 4).
        | "Lotes" >> beam.BatchElements(min_batch_size=args.lote_minimo,
                                        max_batch_size=args.tamanho_lote,
                                        max_batch_duration_secs=args.espera_lote)
        | "ChamarAPI" >> beam.ParDo(ChamarAPI(args.api_url, args.timeout_api, args.tentativas_api))
        | "GravarStream" >> gravar(args.tabela_stream)
    )
    resultado[LimparEvento.ERRO] | "GravarErros" >> gravar(args.tabela_erros)

    (
        resultado.ok
        | "Janela1min" >> beam.WindowInto(window.FixedWindows(60))
        | "ChaveDistritoTipo" >> beam.Map(lambda r: ((r["distrito_policial"], r["tipo_crime"]), 1))
        | "Contar" >> beam.CombinePerKey(sum)
        | "Formatar" >> beam.ParDo(FormatarAgregado())
        | "GravarAgregado" >> gravar(args.tabela_agg)
    )


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--assinatura",
                        default=f"projects/{PROJETO}/subscriptions/crimes-eventos-dataflow")
    parser.add_argument("--tabela_stream", default=f"{PROJETO}:{DATASET}.tb_crimes_stream")
    parser.add_argument("--tabela_erros", default=f"{PROJETO}:{DATASET}.tb_crimes_stream_erros")
    parser.add_argument("--tabela_agg", default=f"{PROJETO}:{DATASET}.tb_crimes_stream_agg_1min")
    parser.add_argument("--tabela_dim", default=f"{PROJETO}.{DATASET}.dim_beat_distrito")
    parser.add_argument("--api_url", default=API_URL, help="URL base da API de predicao")
    parser.add_argument("--tamanho_lote", type=int, default=100, help="eventos por chamada (max)")
    parser.add_argument("--lote_minimo", type=int, default=50,
                        help="segura ate juntar isso de eventos...")
    parser.add_argument("--espera_lote", type=float, default=2.0,
                        help="...ou ate passar esse tempo (s) desde o 1o evento do lote")
    parser.add_argument("--timeout_api", type=float, default=10.0, help="segundos por chamada")
    parser.add_argument("--tentativas_api", type=int, default=3)
    args, beam_args = parser.parse_known_args(argv)

    opcoes = PipelineOptions(beam_args, save_main_session=True)
    opcoes.view_as(StandardOptions).streaming = True
    p = beam.Pipeline(options=opcoes)
    montar(p, args)
    resultado = p.run()
    # Ao gerar o template (--template_location) nada roda: so grava o grafo no GCS.
    if not opcoes.view_as(GoogleCloudOptions).template_location:
        resultado.wait_until_finish()


if __name__ == "__main__":
    logging.getLogger().setLevel(logging.INFO)
    main()
