# PDM — Trabalho Final: streaming com inferência em tempo real, batch e orquestração

Solução de produção de ponta a ponta no Google Cloud. Um pipeline de **streaming** (Pub/Sub → Dataflow)
**chama a API do Cloud Run a cada lote de eventos** e classifica cada ocorrência antes de gravá-la no
BigQuery. Um pipeline **batch** traz, uma semana depois, o desfecho real, e a camada gold compara
**previsão × realidade**. Um **n8n** dispara os jobs, vigia a saúde dos serviços e avisa no Telegram,
onde também dá para consultar o risco de uma ocorrência.

**Domínio:** ocorrências policiais de Chicago cruzadas com o calendário esportivo da cidade.
**Pergunta do modelo:** qual é a probabilidade de uma ocorrência terminar em prisão?

- 🔗 **API em produção:** `https://api-prisao-fhp6gfszha-uc.a.run.app` ([`/docs`](https://api-prisao-fhp6gfszha-uc.a.run.app/docs))
- 🤖 **Bot do Telegram:** [@pdm_crimes_chicago_bot](https://t.me/pdm_crimes_chicago_bot)
- ⚙️ **n8n:** `https://34-134-17-245.sslip.io` (VM ligada até a apresentação)

| Trabalho | O que entregou |
|---|---|
| **1** | Pipeline batch no BigQuery: ingestão da API de Chicago, medallion (bronze, silver, gold) e `gold_janelas` (crimes × jogos) |
| **2** | Streaming (Pub/Sub → Dataflow → BigQuery), view que integra batch e streaming, modelo no Vertex AI Model Registry e API REST no Cloud Run |
| **Final** | O Dataflow **chama a API** a cada lote; golds de risco em tempo real e de monitoramento do modelo; **n8n** orquestrando batch, streaming e alertas; bot no Telegram |

---

## Arquitetura

[![Arquitetura do Trabalho Final](docs/arquitetura_final.svg)](docs/arquitetura_final.svg)

Diagrama em alta resolução: [`docs/arquitetura_final.svg`](docs/arquitetura_final.svg). O diagrama do Trabalho 2,
sem inferência e sem orquestração, continua em [`docs/evidencias/arquitetura.svg`](docs/evidencias/arquitetura.svg).

**A história em 30 segundos.** Cada ocorrência que chega pelo Pub/Sub é classificada pelo modelo **antes** de ser
gravada: o Dataflow pergunta à API "qual a chance desta ocorrência terminar em prisão?" e grava a resposta
junto do evento. Cerca de uma semana depois, o batch traz da prefeitura o desfecho real (`houve_prisao`), e a
`gold_monitoramento_modelo` compara a previsão com a realidade. O n8n opera tudo.

| Camada | Componentes |
|---|---|
| **Batch** | Cloud Scheduler → Cloud Run function `ingest-chicago` (incremental por `updated_on`) → GCS NDJSON → `tb_crimes_bronze_api` → `MERGE` → `tb_crimes_silver` |
| **Streaming + inferência** | Cloud Run Job `gerador-replay` → Pub/Sub `crimes-eventos` → Dataflow (limpeza, lotes de até 100, `ChamarAPI`) → `tb_crimes_stream`, `tb_crimes_stream_erros` (dead-letter) e `tb_crimes_stream_agg_1min` |
| **Serving e MLOps** | Cloud Run `api-prisao` (FastAPI) com o modelo v1 lido de `MODEL_URI`; treino em `model/`, registro no Vertex AI Model Registry (`modelo-prisao`, alias `campeao`) |
| **Gold** | `vw_crimes_unificado` (batch ∪ stream), `gold_risco_tempo_real` (view), `gold_monitoramento_modelo` (previsão × desfecho real) e `ops_execucoes` (log dos workflows) |
| **Orquestração** | n8n numa VM (Docker + Caddy, HTTPS): W1 batch diário, W2 disparo do streaming, W3 saúde a cada 10 min, W4 bot do Telegram. Detalhes em [`orquestracao/README.md`](orquestracao/README.md) |

---

## Como a demonstração funciona

1. **Antes:** subir o Dataflow (`cd streaming && bash run_dataflow.sh`), aquecer a API (`api/deploy.sh --aquecer`) e conferir que a VM do n8n está no ar.
2. **No n8n, executar o W2.** Ele confere se há um job `crimes-streaming-*` ativo, conta os eventos já classificados, dispara o Cloud Run Job `gerador-replay` (com `DURACAO=90`), espera e conta de novo.
3. **O gerador publica** crimes reais, em ordem cronológica e com o relógio acelerado, no Pub/Sub. O Dataflow os limpa, agrupa em lotes, chama `POST /predict/batch` e grava o resultado em `tb_crimes_stream`.
4. **Conferir no BigQuery** que as linhas chegam já com a predição:

```sql
SELECT unique_key, tipo_crime, distrito_policial, prob_prisao, predicao,
       versao_modelo, latencia_api_ms, _status_inferencia
FROM `pdm-crimes-chicago.crimes_chicago.tb_crimes_stream`
WHERE _inferido_em >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)
ORDER BY _inferido_em DESC
LIMIT 20;
```

5. **No Telegram:** o W2 manda o resumo da rodada. `/prever THEFT STREET 19` devolve a probabilidade, `/risco 19` resume o distrito nas últimas 24 h e `/status` mostra a saúde dos serviços. O W3 avisa quando algo quebra.
6. **No n8n:** o histórico de execuções do W1 e do W3, e a tabela `ops_execucoes`, mostram a automação funcionando.
7. **Depois:** drenar o Dataflow (`gcloud dataflow jobs drain <JOB_ID> --region us-central1`), `api/deploy.sh --esfriar`, despublicar o W3 e parar a VM.

---

## Decisões de projeto

| Decisão | Por quê |
|---|---|
| **Inferência em lotes de até 100** (`/predict/batch`) com `BatchElements` com estado | No streaming, o agrupamento simples só juntava eventos dentro de cada bundle (lote médio 1). Com o estado, as chamadas caíram de 3.921 para 56 e o p50 por chamada de ~110 ms para ~32 ms. O preço é ~0,8 s a mais entre publicar e prever, pelo buffer de até 2 s |
| **Uma sessão HTTP por worker, timeout de 10 s e 3 tentativas com backoff exponencial** | Reuso de conexão e retry só para o que pode passar sozinho (rede, timeout, 429/5xx) — [`streaming/inferencia.py`](streaming/inferencia.py) |
| **A falha da API não perde o evento** | O evento é gravado com `_status_inferencia = 'falha_api'` e o motivo. [`streaming/reprocessar_falhas.py`](streaming/reprocessar_falhas.py) e [`sql/14_reprocessar_falhas.sql`](sql/14_reprocessar_falhas.sql) o reclassificam depois |
| **O `MERGE` da silver saiu da consulta agendada do BigQuery e foi para o W1** | A consulta programada falhava por permissão e a silver ficou parada em 19/10. O W1 espera a carga, faz o `MERGE` idempotente (só atualiza se o `updated_on` é mais novo), valida e registra. Na recuperação de 02/12, 28.321 linhas foram afetadas |
| **O n8n chama o Cloud Scheduler e o Cloud Run por API, com a conta `sa-n8n`** | A `ingest-chicago` exige token de identidade (OIDC), e a credencial do n8n gera token de acesso. A chave fica só na credencial do n8n, nunca em node nem no Git |
| **Alerta só na mudança de estado** (W3) | Um serviço fora do ar gera uma mensagem, e não uma a cada 10 minutos |
| **O gerador é um Cloud Run Job parametrizado por variáveis** (`CORTE`, `VELOCIDADE`, `DURACAO`, `SUJO`) | O n8n consegue disparar o replay e mudar os parâmetros de cada execução sem rebuild |
| **API sem instância mínima** | Evita custo parado. O cold start é de ~22 s, então se aquece antes da demonstração (`--aquecer`) |
| **O ciclo MLOps se fecha na gold** | `gold_monitoramento_modelo` junta a previsão do streaming com o desfecho real do batch (precisão, recall e Brier por dia e por versão do modelo) |

---

## Métricas

| Métrica | Valor | Fonte |
|---|---|---|
| Eventos classificados por rodada de ~3 min de replay | 5.503 a 5.520, com **0** `falha_api` | [`inferencia_streaming.txt`](docs/evidencias/inferencia_streaming.txt) |
| Chamadas à API por rodada (antes → depois do batching real) | 3.921 → 56; lote médio de 68 e máximo de 100 | idem |
| p50 de uma chamada à API (antes → depois) | ~110 ms → ~32 ms | idem |
| p50 publicação → predição gravada | ~0,8 s → ~1,6 s | idem |
| `/predict/batch` com 100 itens, sem concorrência | 17 ms de inferência (mediana), 411 itens/s | [`carga_predict_batch.txt`](docs/evidencias/carga_predict_batch.txt) |
| `/predict/batch` com 16 lotes em paralelo | 1.971 itens/s, 30 de 30 lotes sem erro | idem |
| Cold start da API | ~22 s na primeira chamada | [`inferencia_streaming.txt`](docs/evidencias/inferencia_streaming.txt) |
| Modelo (teste 2026) | PR-AUC 0,642 e log loss 0,296, contra 0,529 e 0,331 do baseline | [`model/README.md`](model/README.md) |

---

## Ambiente

| Recurso | Valor |
|---|---|
| Projeto GCP | `pdm-crimes-chicago` |
| Dataset BigQuery | `crimes_chicago` |
| Bucket GCS | `crimes-chicago-pdm-2026` |
| Região | `us-central1` |
| Tópico Pub/Sub | `crimes-eventos` |
| Cloud Run | serviço `api-prisao` e Job `gerador-replay` |
| VM do n8n | `n8n-vm` (e2-small), conta de serviço `sa-n8n` |

---

## Estrutura do repositório

```
.
├── producer/       # gerador de eventos (publisher.py) e Cloud Run Job gerador-replay
├── streaming/      # pipeline Dataflow (limpeza + inferência), ingestão batch e testes
├── model/          # treino e registro no Vertex AI
├── api/            # API REST (FastAPI) e deploy no Cloud Run
├── orquestracao/   # n8n: infra (VM, Docker, Caddy) e workflows W1 a W4 (JSON)
├── sql/            # tabelas, views, MERGE, colunas de inferência e consultas da demonstração
└── docs/           # diagramas, evidências e plano do Trabalho Final
```

---

## Evidências

| O que mostra | Arquivo |
|---|---|
| Streaming com inferência: contagens, latência e amostra | [`inferencia_streaming.txt`](docs/evidencias/inferencia_streaming.txt) |
| Grafo do Dataflow com `ChamarAPI` e contadores do Beam | [`dataflow_grafo_inferencia.jpg`](docs/evidencias/dataflow_grafo_inferencia.jpg), [`dataflow_contadores_inferencia.jpg`](docs/evidencias/dataflow_contadores_inferencia.jpg) |
| Teste de carga do `/predict/batch` | [`carga_predict_batch.txt`](docs/evidencias/carga_predict_batch.txt) |
| Execução do W1 e tabela `ops_execucoes` | [`w1.png`](docs/evidencias/w1.png), [`ops_execuções.png`](docs/evidencias/ops_execu%C3%A7%C3%B5es.png) |
| Execuções do W2 e do W3 no n8n | [`W2_execuções.png`](docs/evidencias/W2_execu%C3%A7%C3%B5es.png), [`W3_execuções.png`](docs/evidencias/W3_execu%C3%A7%C3%B5es.png) |
| Bot do Telegram e alertas do W3 | [`w4_n8n_workflow.jpg`](docs/evidencias/w4_n8n_workflow.jpg), `w4_telegram_*.jpg` |
| Testes automatizados | [`pytest.txt`](docs/evidencias/pytest.txt) |
| Trabalho 2: conferência do streaming, backfill e latência | [`conferencia_streaming.txt`](docs/evidencias/conferencia_streaming.txt), [`validacao_backfill.txt`](docs/evidencias/validacao_backfill.txt), [`latencia_cloudrun.txt`](docs/evidencias/latencia_cloudrun.txt) |

---

## Entregáveis do Trabalho Final

- [ ] Apresentação em PDF, com o link deste repositório
- [x] Código dos pipelines: [`streaming/`](streaming/) e [`producer/`](producer/)
- [x] API REST e container (Cloud Run): [`api/`](api/)
- [x] Workflows exportados do n8n (JSON): [`orquestracao/workflows/`](orquestracao/workflows/)
- [x] Scripts SQL das camadas medallion e consultas finais: [`sql/`](sql/) (golds, `ops_execucoes` e queries do W1 em [`sql/20` a `sql/26`](sql/))
- [x] README com o diagrama de arquitetura (este arquivo)

---

# Detalhes técnicos herdados do Trabalho 2

As seções abaixo documentam as peças construídas no Trabalho 2, que o Trabalho Final reaproveita.

## Particionamento e processamento

| Tabela | Partição e cluster | Por quê |
|---|---|---|
| `tb_crimes_bronze_api` | Dia de ingestão | Cada execução cai em uma partição, e o MERGE diário lê só os últimos 2 dias |
| `tb_crimes_silver_v2` | Mês de `data_ocorrencia`; cluster por distrito e tipo | Cerca de 310 partições, dentro do limite de 10.000, com as chaves usadas nas consultas |
| `tb_crimes_stream` | `data_ocorrencia`; cluster por distrito e tipo | Mesmas chaves da silver e das consultas |
| `tb_crimes_stream_erros` | Dia de recebimento | Separa os eventos rejeitados por dia |
| `tb_crimes_stream_agg_1min` | Dia da janela; cluster por distrito | Consulta das contagens de 1 minuto |
| `gold_treino_prisao` | Ano | Cada split lê só os seus anos, e a separação temporal fica visível |

| Processamento | Papel |
|---|---|
| **Batch** | Carrega o histórico pela API oficial e captura reclassificações por `updated_on` |
| **Streaming** | Reapresenta crimes reais a partir de 01/10/2026, valida cada evento e grava no BigQuery com baixa latência |
| **Inferência** | Carrega modelo e janelas de jogo uma vez no startup, para responder sem consultar o BigQuery |

---

## 1️⃣ Pub/Sub e integração no BigQuery

O gerador `producer/publisher.py` reapresenta crimes reais da API oficial a partir
de uma data de corte, em ordem cronológica e com o relógio acelerado. Os eventos
vão em JSON para o tópico `crimes-eventos`, sem o campo `arrest`, que é o alvo do
modelo.

A view `vw_crimes_unificado` lê o batch até 30/09/2026 e o streaming a partir de
01/10/2026, com a coluna `origem`.

- Gerador e demonstração: [`streaming/README.md`](streaming/README.md)
- View: [`sql/11_vw_unificada.sql`](sql/11_vw_unificada.sql)
- Consultas da demonstração: [`sql/30_demo_ao_vivo.sql`](sql/30_demo_ao_vivo.sql)

Como rodar, depois de preparar o ambiente descrito em `streaming/README.md`:

```bash
cd producer
python publisher.py --corte 2026-10-01 --velocidade 1440 --sujo 0.05
```

---

## 2️⃣ Streaming (Dataflow) e ingestão batch

**Streaming:** o pipeline Apache Beam lê a assinatura `crimes-eventos-dataflow`,
aplica as regras da silver e grava em `tb_crimes_stream`. Eventos inválidos vão
para `tb_crimes_stream_erros` com o motivo, e `tb_crimes_stream_agg_1min` guarda a
contagem por janelas de 60 segundos.

**Batch:** a função `ingest-chicago` lê a API oficial de forma paginada e
incremental, grava NDJSON no GCS e carrega `tb_crimes_bronze_api`. Um MERGE
idempotente atualiza a silver.

- Streaming: [`streaming/README.md`](streaming/README.md)
- Batch: [`streaming/batch/README.md`](streaming/batch/README.md)
- Evidências: [conferência do streaming](docs/evidencias/conferencia_streaming.txt),
  [grafo do Dataflow](docs/evidencias/dataflow_grafo_job.jpg) e
  [validação do backfill](docs/evidencias/validacao_backfill.txt)

Resultados registrados em 21/10/2026: 7.603 eventos no replay, latência mediana de
158 ms entre publicação e gravação, e 8.662.966 registros no backfill, sem diferença
em relação à API oficial em nenhum ano.

Como rodar:

```bash
# Streaming: infraestrutura, uma vez
bash streaming/setup_gcp.sh

# Streaming: subir o job; drene depois de usar, porque ele cobra enquanto estiver de pé
cd streaming && bash run_dataflow.sh

# Batch: disparo incremental manual
URL=$(gcloud functions describe ingest-chicago --gen2 --region us-central1 --format='value(serviceConfig.uri)')
curl -H "Authorization: Bearer $(gcloud auth print-identity-token)" "$URL?mode=incremental"
```

---

## 3️⃣ Modelo

Prevê a probabilidade de uma ocorrência terminar em prisão. O treino usa 2021–2024,
a validação usa 2025 e o teste usa 2026 até a última janela de jogo conhecida. Os
candidatos são regressão logística e HistGradientBoosting, comparados com a taxa de
prisão por tipo de crime.

O campeão foi o HistGradientBoosting. No teste, obteve PR-AUC de 0,642 e log loss de
0,296, contra 0,529 e 0,331 do baseline.

O campeão está no Vertex AI Model Registry como `modelo-prisao`, com o alias
`campeao`, e a API em produção usa a versão v1.

Detalhes em [`model/README.md`](model/README.md).

Como rodar, com Python 3.12:

```bash
cd model
pip install -r requirements-dev.txt
pytest tests -q
python treinar.py v0
python treinar.py completo

IMAGEM=$(gcloud run services describe api-prisao --region us-central1 \
  --format='value(spec.template.spec.containers[0].image)')
python registrar.py --artefatos artefatos/completo --container "$IMAGEM"
```

---

## 4️⃣ API REST no Cloud Run

Serviço de inferência em tempo real. Recebe uma ocorrência policial e devolve
a probabilidade de ela terminar em prisão.

### Endpoints

| Método | Rota | O que faz |
|---|---|---|
| `GET` | `/health` | 200 com o modelo carregado, 503 se o startup falhou |
| `GET` | `/model-info` | Versão, origem e contrato de features do modelo |
| `POST` | `/predict` | Uma ocorrência → `prob_prisao`, versão e latência |
| `POST` | `/predict/batch` | Até 500 ocorrências numa chamada |
| `GET` | `/docs` | Swagger UI |

### Exemplo

```bash
curl -X POST "https://api-prisao-fhp6gfszha-uc.a.run.app/predict" \
  -H 'Content-Type: application/json' \
  -d '{
    "tipo_crime": "NARCOTICS",
    "local_ocorrencia": "STREET",
    "distrito_policial": 19,
    "data_hora_local_chicago": "2026-07-04T19:00:00",
    "eh_domestico": false
  }'
```

Resposta real da API com o modelo v1:

```json
{
  "prob_prisao": 0.957003,
  "predicao": true,
  "limiar": 0.5,
  "teve_jogo": false,
  "teve_jogo_origem": "consultado",
  "id_janela": null,
  "unique_key": null,
  "versao_modelo": "v1",
  "latencia_ms": 13.379
}
```

### Rodando local

```bash
cd api
pip install -r requirements-dev.txt
python scripts/criar_modelo_v0_stub.py --saida data/modelo_stub
MODEL_URI=data/modelo_stub/model.joblib uvicorn app.main:app --port 8080
```

### Justificativa de processamento

A feature `teve_jogo` exige saber se a ocorrência caiu numa janela pós-jogo da
`gold_janelas` — informação que **o evento do Pub/Sub não carrega**.

Consultar o BigQuery a cada requisição resolveria, ao custo de centenas de
milissegundos. Como são 5.404 janelas e menos de 1 MB, a API carrega o
conjunto inteiro em memória no startup e resolve localmente, por busca binária
com prefixo de máximo do fim — estrutura necessária porque as janelas se
sobrepõem (doubleheaders da MLB geram duas janelas no mesmo estádio).

O modelo também é carregado uma única vez, no startup, a partir de `MODEL_URI`.

**Latência medida no Cloud Run:** mediana de 303,68 ms no total, incluindo rede e TLS,
e de 15,66 ms só na inferência, em 20 requisições com o cold start excluído
([evidência](docs/evidencias/latencia_cloudrun.txt)).

Detalhes completos em [`api/README-api.md`](api/README-api.md).

---
