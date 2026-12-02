-- W1: registra a execução em ops_execucoes (sql/20). Parâmetros nomeados enviados pelo n8n:
--   @execucao_id ($execution.id), @inicio (Config.inicio, UTC), @status ('ok' | 'falha'),
--   @etapa, @linhas_afetadas (-1 = não se aplica, vira NULL), @detalhe (JSON em texto).
-- Mesma instrução do nó "Grava ops_execucoes" do W1.
INSERT INTO `pdm-crimes-chicago.crimes_chicago.ops_execucoes` (workflow, execucao_id, inicio, fim, status, etapa, linhas_afetadas, detalhe) VALUES ('W1', @execucao_id, TIMESTAMP(@inicio), CURRENT_TIMESTAMP(), @status, @etapa, NULLIF(@linhas_afetadas, -1), @detalhe);
