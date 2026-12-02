-- Log de execução dos workflows do n8n (W1, W2, W3...). Cada execução grava uma linha
-- (ver sql/24_w1_registra_execucao.sql). Particionada por dia e agrupada por workflow.
-- Definição exportada do BigQuery em 02/12/2026 (INFORMATION_SCHEMA.TABLES.ddl); tabela criada pelo Samuel.
CREATE TABLE IF NOT EXISTS `pdm-crimes-chicago.crimes_chicago.ops_execucoes`
(
  workflow STRING NOT NULL OPTIONS(description="W1, W2, W3..."),
  execucao_id STRING OPTIONS(description="id da execucao no n8n ($execution.id)"),
  inicio TIMESTAMP NOT NULL OPTIONS(description="inicio da execucao (UTC)"),
  fim TIMESTAMP OPTIONS(description="fim da execucao (UTC)"),
  status STRING NOT NULL OPTIONS(description="ok | falha"),
  etapa STRING OPTIONS(description="ultima etapa concluida, ou a etapa que falhou"),
  linhas_afetadas INT64 OPTIONS(description="linhas afetadas pela etapa principal (no W1: o MERGE)"),
  detalhe STRING OPTIONS(description="JSON em texto com os numeros da execucao ou a mensagem de erro")
)
PARTITION BY DATE(inicio)
CLUSTER BY workflow
OPTIONS(
  description="Log de execucao dos workflows do n8n (Trabalho Final)"
);
