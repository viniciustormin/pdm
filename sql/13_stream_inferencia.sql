-- Trabalho Final: colunas da inferencia em tempo real na tabela de streaming.
-- O Dataflow chama a API do Cloud Run (POST /predict/batch) e anexa o resultado ao
-- evento antes de gravar. ADD COLUMN preserva os dados ja gravados (o replay do T2
-- fica com essas colunas nulas). prob_prisao e teve_jogo ja existiam desde o T2.
ALTER TABLE `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
  ADD COLUMN IF NOT EXISTS predicao           BOOL      OPTIONS(description = 'prob_prisao >= limiar da API'),
  ADD COLUMN IF NOT EXISTS versao_modelo      STRING    OPTIONS(description = 'versao do modelo que classificou o evento'),
  ADD COLUMN IF NOT EXISTS latencia_api_ms    FLOAT64   OPTIONS(description = 'ida e volta da chamada ao /predict/batch (lote inteiro)'),
  ADD COLUMN IF NOT EXISTS _inferido_em       TIMESTAMP OPTIONS(description = 'quando a predicao foi anexada (UTC)'),
  ADD COLUMN IF NOT EXISTS _status_inferencia STRING    OPTIONS(description = 'ok | falha_api'),
  ADD COLUMN IF NOT EXISTS _motivo_inferencia STRING    OPTIONS(description = 'motivo da falha, quando _status_inferencia = falha_api');

ALTER TABLE `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
  ALTER COLUMN prob_prisao SET OPTIONS(description = 'probabilidade de prisao dada pela API no momento do evento'),
  ALTER COLUMN teve_jogo   SET OPTIONS(description = 'janela pos-jogo no distrito, resolvida pela API');
