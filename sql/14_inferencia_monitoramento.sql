-- Consultas de acompanhamento da inferencia no streaming (usadas pelo W3 de saude e na demo).

-- 14.1 Saude da inferencia nos ultimos 15 minutos (o W3 alerta se falha_api > 0)
SELECT
  COUNT(*)                                          AS eventos,
  COUNTIF(_status_inferencia = 'ok')                AS inferidos,
  COUNTIF(_status_inferencia = 'falha_api')         AS falha_api,
  ROUND(AVG(prob_prisao), 4)                        AS prob_media,
  APPROX_QUANTILES(latencia_api_ms, 100)[OFFSET(50)] AS p50_latencia_api_ms,
  APPROX_QUANTILES(TIMESTAMP_DIFF(_inferido_em, _publicado_em, MILLISECOND), 100)[OFFSET(50)]
                                                    AS p50_publicacao_ate_predicao_ms,
  MAX(_processado_em)                               AS ultimo_evento
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 15 MINUTE);

-- 14.2 Falhas recentes, por motivo
SELECT REGEXP_EXTRACT(_motivo_inferencia, r'^[^(:]+') AS motivo, COUNT(*) AS n,
       MIN(_processado_em) AS primeira, MAX(_processado_em) AS ultima
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _status_inferencia = 'falha_api'
  AND _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
GROUP BY 1 ORDER BY n DESC;

-- 14.3 Eventos sem predicao, para reclassificar (ex.: a API estava fora)
SELECT unique_key, event_id, tipo_crime, local_ocorrencia, distrito_policial,
       data_hora_local_chicago, eh_domestico
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _status_inferencia = 'falha_api'
QUALIFY ROW_NUMBER() OVER (PARTITION BY unique_key ORDER BY _processado_em DESC) = 1;
