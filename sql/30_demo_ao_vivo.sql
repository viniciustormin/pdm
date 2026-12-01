-- Consultas para rodar AO VIVO enquanto o gerador publica (Trabalho Final).
-- Todas filtram por _processado_em: mostram so o que chegou durante a demo.

-- 1. Eventos chegando, ja classificados pelo modelo (rodar 2-3 vezes)
SELECT
  COUNT(*)                                   AS eventos,
  COUNTIF(_status_inferencia = 'ok')         AS com_predicao,
  COUNTIF(_status_inferencia = 'falha_api')  AS falha_api,
  COUNTIF(predicao)                          AS alto_risco,
  (SELECT COUNT(*) FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream_erros`
    WHERE _recebido_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE)) AS rejeitados_limpeza
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE);

-- 2. Ultimos eventos com a predicao anexada e a latencia de cada etapa
SELECT _processado_em, unique_key, data_hora_local_chicago, distrito_policial, tipo_crime,
       ROUND(prob_prisao, 3) AS prob_prisao, predicao, teve_jogo, versao_modelo,
       ROUND(latencia_api_ms) AS api_ms,
       TIMESTAMP_DIFF(_inferido_em, _publicado_em, MILLISECOND) AS publicacao_ate_predicao_ms
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE)
ORDER BY _processado_em DESC LIMIT 10;

-- 3. Tipos de crime com maior probabilidade media de prisao no que chegou agora
SELECT tipo_crime, COUNT(*) AS n, ROUND(AVG(prob_prisao), 3) AS prob_media
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _processado_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE)
  AND _status_inferencia = 'ok'
GROUP BY 1 HAVING n >= 5 ORDER BY prob_media DESC LIMIT 10;

-- 4. Agregado em janelas de 1 minuto feito pelo Dataflow
SELECT janela_inicio, SUM(n) AS eventos, COUNT(DISTINCT distrito_policial) AS distritos
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream_agg_1min`
WHERE janela_inicio >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 15 MINUTE)
GROUP BY 1 ORDER BY 1 DESC;
