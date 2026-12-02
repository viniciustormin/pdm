-- Gold de tempo real: últimas 24 h do streaming por distrito × hora × tipo de crime.
-- Janela por _processado_em (o stream é replay de outubro: a data do evento não serve).
-- Cada ocorrência conta uma vez: fica a primeira chegada com predição (ou a primeira chegada).
-- Alto risco = prob_prisao >= 0,5 (limiar da API). Lida pelo /risco do bot (sql/26).
-- Definição exportada do BigQuery em 02/12/2026 (INFORMATION_SCHEMA.TABLES.ddl); view criada pelo Samuel.
CREATE OR REPLACE VIEW `pdm-crimes-chicago.crimes_chicago.gold_risco_tempo_real`
OPTIONS(
  description="Ultimas 24 h do streaming: ocorrencias, prob. de prisao e alto risco por distrito x hora x tipo"
)
AS WITH eventos AS (
  SELECT
    distrito_policial,
    hora_ocorrencia,
    tipo_crime,
    prob_prisao,
    _status_inferencia,
    _processado_em
  FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
  WHERE _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 24 HOUR)
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY unique_key ORDER BY prob_prisao IS NULL, _processado_em) = 1
)
SELECT
  distrito_policial,
  hora_ocorrencia,
  tipo_crime,
  COUNT(*)                                     AS n_ocorrencias,
  COUNTIF(prob_prisao IS NOT NULL)             AS n_com_predicao,
  COUNTIF(_status_inferencia = 'falha_api')    AS n_sem_predicao,
  COUNTIF(prob_prisao >= 0.5)                  AS n_alto_risco,
  SUM(prob_prisao)                             AS soma_prob,
  ROUND(AVG(prob_prisao), 4)                   AS prob_media,
  MAX(_processado_em)                          AS ultimo_evento
FROM eventos
GROUP BY distrito_policial, hora_ocorrencia, tipo_crime;
