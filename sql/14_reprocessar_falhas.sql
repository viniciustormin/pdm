-- Reprocessamento dos eventos que ficaram sem predicao (_status_inferencia = 'falha_api').
-- Usado pelo W2/W3 do n8n e pelo streaming/reprocessar_falhas.py (mesmas duas consultas):
--   1) 14R.1 monta o corpo pronto para POST {api_url}/predict/batch (ate 500 eventos)
--   2) a resposta da API volta inteira como @resposta (STRING JSON) para o 14R.2
-- So pega linhas com mais de 90 min: o Dataflow grava por streaming insert, e linhas
-- ainda no buffer de streaming nao aceitam UPDATE.

-- 14R.1 Corpo da requisicao (mesmo tratamento de streaming/inferencia.py:para_ocorrencia)
SELECT TO_JSON_STRING(STRUCT(ARRAY_AGG(STRUCT(
         unique_key,
         tipo_crime,
         IFNULL(NULLIF(TRIM(local_ocorrencia), ''), 'NAO_INFORMADO')             AS local_ocorrencia,
         distrito_policial,
         FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%S', data_hora_local_chicago)          AS data_hora_local_chicago,
         IFNULL(eh_domestico, FALSE)                                             AS eh_domestico)
       ORDER BY unique_key LIMIT 500) AS ocorrencias)) AS corpo,
       COUNT(*) AS pendentes
FROM (
  SELECT * FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
  WHERE _status_inferencia = 'falha_api'
    AND _processado_em < TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 90 MINUTE)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY unique_key ORDER BY _processado_em DESC) = 1
);

-- 14R.2 Grava as predicoes devolvidas pela API (@resposta = JSON de /predict/batch)
UPDATE `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream` t
SET prob_prisao        = r.prob_prisao,
    predicao           = r.predicao,
    teve_jogo          = r.teve_jogo,
    versao_modelo      = r.versao_modelo,
    latencia_api_ms    = r.latencia_media_ms,
    _inferido_em       = CURRENT_TIMESTAMP(),
    _status_inferencia = 'ok',
    _motivo_inferencia = CONCAT('reprocessado; antes: ', IFNULL(t._motivo_inferencia, '?'))
FROM (
  SELECT JSON_VALUE(p, '$.unique_key')                          AS unique_key,
         CAST(JSON_VALUE(p, '$.prob_prisao') AS FLOAT64)        AS prob_prisao,
         CAST(JSON_VALUE(p, '$.predicao') AS BOOL)              AS predicao,
         CAST(JSON_VALUE(p, '$.teve_jogo') AS BOOL)             AS teve_jogo,
         JSON_VALUE(@resposta, '$.versao_modelo')               AS versao_modelo,
         CAST(JSON_VALUE(@resposta, '$.latencia_media_ms') AS FLOAT64) AS latencia_media_ms
  FROM UNNEST(JSON_QUERY_ARRAY(@resposta, '$.predicoes')) AS p
) r
WHERE t.unique_key = r.unique_key
  AND t._status_inferencia = 'falha_api'
  AND t._processado_em < TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 90 MINUTE);
