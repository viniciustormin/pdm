-- /risco DISTRITO: lê a gold_risco_tempo_real (sql/26_bot_risco_distrito.sql, do Samuel).
-- Mesmas colunas da versão anterior (sobre a tb_crimes_stream), então o "Formatar risco" não muda.
-- Sem NULL na saída: distrito sem dados (ex.: 13) com NULL travava o nó do BigQuery no n8n; o formatador já trata n = 0.
-- {{ $json.distrito }} é preenchido pelo n8n com o distrito do nó "Ler comando", já validado como inteiro de 1 a 31.
WITH g AS (
  SELECT * FROM `pdm-crimes-chicago.crimes_chicago.gold_risco_tempo_real`
  WHERE distrito_policial = {{ $json.distrito }}
),
tipos AS (
  SELECT tipo_crime, SUM(n_com_predicao) AS n, SAFE_DIVIDE(SUM(soma_prob), SUM(n_com_predicao)) AS p
  FROM g GROUP BY tipo_crime HAVING SUM(n_com_predicao) > 0
)
SELECT
  (SELECT IFNULL(SUM(n_ocorrencias), 0) FROM g) AS n_ocorrencias,
  (SELECT IFNULL(SUM(n_com_predicao), 0) FROM g) AS n_com_predicao,
  (SELECT IFNULL(ROUND(SAFE_DIVIDE(SUM(soma_prob), SUM(n_com_predicao)), 4), 0) FROM g) AS prob_media,
  (SELECT IFNULL(SUM(n_alto_risco), 0) FROM g) AS n_alto_risco,
  (SELECT IFNULL(FORMAT_TIMESTAMP('%d/%m %H:%M', MAX(ultimo_evento), 'America/Sao_Paulo'), '') FROM g) AS ultimo_evento_brt,
  (SELECT IFNULL(STRING_AGG(FORMAT('%s: %d, %.0f%%', tipo_crime, n, 100 * p), ' | ' ORDER BY n DESC LIMIT 3), '') FROM tipos) AS top_tipos
-- Mesma instrução do nó "Consultar risco" do W4 (orquestracao/workflows/w4_bot_telegram.json).
