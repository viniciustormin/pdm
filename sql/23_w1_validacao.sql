-- Trabalho Final: validacao final do W1, depois do MERGE e do recalculo da gold.
--   __INICIO__ = Config.inicio do n8n (UTC, 'AAAA-MM-DD HH:MM:SS'): so conta a bronze desta execucao.
--   silver_alcancou_bronze = o maior updated_on carregado nesta execucao ja esta na silver.
SELECT
  FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', s.max_updated)              AS silver_max_updated,
  FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', b.max_updated)              AS bronze_max_updated_execucao,
  CAST(s.ultimo_crime AS STRING)                                    AS silver_ultimo_crime,
  s.linhas                                                          AS silver_linhas,
  g.previsoes                                                       AS gold_previsoes,
  g.com_desfecho                                                    AS gold_com_desfecho,
  g.precisao                                                        AS gold_precisao,
  g.brier                                                           AS gold_brier,
  (b.max_updated IS NOT NULL AND s.max_updated >= b.max_updated)    AS silver_alcancou_bronze
FROM (
  SELECT MAX(updated_on) AS max_updated, MAX(data_ocorrencia) AS ultimo_crime, COUNT(*) AS linhas
  FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_silver`
) s
CROSS JOIN (
  SELECT MAX(SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%E*S', updated_on)) AS max_updated
  FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_bronze_api`
  WHERE DATE(_ingested_at) >= DATE_SUB(CURRENT_DATE(), INTERVAL 1 DAY)
    AND _ingested_at >= TIMESTAMP('__INICIO__')
) b
CROSS JOIN (
  SELECT SUM(n_previsoes) AS previsoes, SUM(n_com_desfecho) AS com_desfecho,
         MAX(precisao) AS precisao, MAX(brier) AS brier
  FROM `pdm-crimes-chicago.crimes_chicago.gold_monitoramento_modelo`
  WHERE nivel = 'total'
) g
;
-- Mesma instrução do nó "Valida" do W1. __INICIO__ é trocado pelo n8n antes de enviar.
