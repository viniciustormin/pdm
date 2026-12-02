-- Trabalho Final: monitoramento do modelo em producao (previsao x realidade).
--
-- O Dataflow grava em tb_crimes_stream a previsao da API no momento do evento. O desfecho
-- real (houve_prisao) chega depois pelo batch: a ingestao diaria traz o registro da
-- prefeitura e o MERGE do W1 atualiza a tb_crimes_silver. Esta tabela junta as duas pontas.
-- Recalculada pelo W1 depois de cada MERGE (CREATE OR REPLACE: idempotente).
--
-- Regras:
--   * so previsoes com _status_inferencia = 'ok' (falha_api nao tem probabilidade)
--   * uma previsao por ocorrencia e versao do modelo: a primeira (o que o modelo disse
--     quando o evento chegou); replays repetidos do mesmo crime nao contam duas vezes
--   * dia = data_ocorrencia (dia simulado do crime). O replay comprime varios dias em
--     minutos, entao o dia da inferencia nao separa nada
--   * predicao = prob_prisao >= limiar da API (0,5), exatamente como a API devolveu
--   * nivel 'dia' (por dia e versao) e nivel 'total' (por versao, data_ocorrencia nula)
CREATE OR REPLACE TABLE `pdm-crimes-chicago.crimes_chicago.gold_monitoramento_modelo`
OPTIONS(description = 'Previsao do streaming x prisao real trazida pelo batch, por dia e versao do modelo')
AS
WITH previsoes AS (
  SELECT
    unique_key,
    SAFE_CAST(unique_key AS INT64) AS id,
    data_ocorrencia,
    versao_modelo,
    prob_prisao,
    predicao
  FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
  WHERE _status_inferencia = 'ok'
    AND prob_prisao IS NOT NULL
    AND versao_modelo IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY unique_key, versao_modelo ORDER BY _inferido_em, _processado_em) = 1
),

pares AS (
  SELECT
    p.data_ocorrencia,
    p.versao_modelo,
    p.prob_prisao,
    p.predicao,
    s.houve_prisao                       -- nulo quando o batch ainda nao trouxe o desfecho
  FROM previsoes p
  LEFT JOIN `pdm-crimes-chicago.crimes_chicago.tb_crimes_silver` s
    ON s.unique_key = p.id
),

marcados AS (
  SELECT
    *,
    houve_prisao IS NOT NULL                     AS tem_desfecho,
    IF(houve_prisao IS NULL, NULL, CAST(houve_prisao AS INT64)) AS y_real
  FROM pares
),

por_dia AS (
  SELECT 'dia' AS nivel, versao_modelo, data_ocorrencia,
    COUNT(*) AS n_previsoes,
    COUNTIF(tem_desfecho) AS n_com_desfecho,
    COUNTIF(tem_desfecho AND y_real = 1)                 AS prisoes_reais,
    COUNTIF(tem_desfecho AND predicao)                 AS previstos_prisao,
    COUNTIF(tem_desfecho AND predicao AND y_real = 1)    AS vp,
    COUNTIF(tem_desfecho AND predicao AND y_real = 0)    AS fp,
    COUNTIF(tem_desfecho AND NOT predicao AND y_real = 1) AS fn,
    COUNTIF(tem_desfecho AND NOT predicao AND y_real = 0) AS vn,
    AVG(IF(tem_desfecho, prob_prisao, NULL))           AS prob_media,
    AVG(IF(tem_desfecho, POW(prob_prisao - y_real, 2), NULL)) AS brier
  FROM marcados
  GROUP BY versao_modelo, data_ocorrencia
),

total AS (
  SELECT 'total' AS nivel, versao_modelo, CAST(NULL AS DATE) AS data_ocorrencia,
    COUNT(*),
    COUNTIF(tem_desfecho),
    COUNTIF(tem_desfecho AND y_real = 1),
    COUNTIF(tem_desfecho AND predicao),
    COUNTIF(tem_desfecho AND predicao AND y_real = 1),
    COUNTIF(tem_desfecho AND predicao AND y_real = 0),
    COUNTIF(tem_desfecho AND NOT predicao AND y_real = 1),
    COUNTIF(tem_desfecho AND NOT predicao AND y_real = 0),
    AVG(IF(tem_desfecho, prob_prisao, NULL)),
    AVG(IF(tem_desfecho, POW(prob_prisao - y_real, 2), NULL))
  FROM marcados
  GROUP BY versao_modelo
),

juntos AS (
  SELECT * FROM por_dia
  UNION ALL
  SELECT * FROM total
)

SELECT
  nivel,
  versao_modelo,
  data_ocorrencia,
  n_previsoes,
  n_com_desfecho,
  prisoes_reais,
  previstos_prisao,
  vp, fp, fn, vn,
  ROUND(SAFE_DIVIDE(vp + vn, n_com_desfecho), 4) AS acuracia,
  ROUND(SAFE_DIVIDE(vp, vp + fp), 4)             AS precisao,
  ROUND(SAFE_DIVIDE(vp, vp + fn), 4)             AS recall,
  ROUND(brier, 4)                                AS brier,
  ROUND(prob_media, 4)                           AS prob_media,
  ROUND(SAFE_DIVIDE(prisoes_reais, n_com_desfecho), 4) AS taxa_real,
  CURRENT_TIMESTAMP()                            AS calculado_em
FROM juntos
;
-- Mesma instrução do nó "Recalcula gold_monitoramento" do W1 (orquestracao/workflows/w1_batch_diario.json).
