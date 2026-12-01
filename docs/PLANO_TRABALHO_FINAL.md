# Trabalho Final — PDM · Plano e divisão

| Marco | Data |
|---|---|
| Código no GitHub + workflows exportados + prints em `docs/evidencias/` | **ter 01/12, 23h** (prazo interno) |
| Entrega (PDF com link do GitHub) | **qua 02/12, 23:59** — meta: 20h |
| Apresentação ao vivo (máx. 10 min, passou = zero na apresentação) | **sex 04/12** |

O que o enunciado pede, em uma linha: **Pub/Sub → Dataflow que chama a API do Cloud Run a cada evento → resultado no BigQuery (Silver/Gold) e num frontend → tudo operado por n8n.**

| Critério | Peso | Quem garante |
|---|---|---|
| Fluxo de tempo real enriquecido ao vivo | 35% | Cleiver (Dataflow + API), Vinícius (API aguenta o tranco) |
| Orquestração e automação ao vivo | 25% | Igor (n8n), Samuel (workflow batch), Vinícius (bot) |
| Código e repositório | 30% | todos — tratamento de erros, eficiência das requisições, SQL e workflows legíveis |
| Apresentação | 10% | Igor (slides), todos (ensaio) |

---

## Ponto de partida (o que já está no ar)

| Peça | Estado |
|---|---|
| Ingestão batch (`ingest-chicago` + Scheduler 07:00 CT) | ✅ rodando todo dia desde 21/10 |
| MERGE bronze → silver (consulta programada) | ❌ **falha desde o início** (permissão do DTS) → silver parada em 19/10. **Resolvido no T-Final movendo o MERGE para o n8n** (W1) |
| Pub/Sub `crimes-eventos` + gerador de replay | ✅ (o gerador roda à mão, no Cloud Shell) |
| Dataflow (limpeza, dead-letter, janela 1 min) | ✅ código pronto; job desligado |
| API `api-prisao` (pública, modelo v1, `/predict/batch` até 500) | ✅ `https://api-prisao-fhp6gfszha-uc.a.run.app` |
| Modelo `modelo-prisao` v1 no Vertex Model Registry | ✅ |
| `tb_crimes_stream.prob_prisao` | reservada, vazia — é o que o TF preenche |

---

## Arquitetura alvo

```
                         ┌──────────────────────── n8n (VM nossa) ───────────────────────┐
                         │ W1 batch diário   W2 disparo do streaming   W3 saúde/alertas   │
                         │ W4 bot Telegram   (W5 monitoramento do modelo, se der tempo)   │
                         └───┬───────────────────┬──────────────────────┬─────────────────┘
                             │ dispara           │ dispara              │ checa / alerta
                             ▼                   ▼                      ▼
API oficial ─► ingest-chicago ─► GCS ─► bronze_api ─MERGE─► silver ─► gold_*         Telegram
                                                              ▲
Cloud Run Job gerador-replay ─► Pub/Sub ─► Dataflow ──────────┤
                                            │  POST /predict/batch (lotes)            ▲
                                            ▼                                          │
                                      api-prisao (Cloud Run) ◄───────── bot /prever ───┘
                                            │
                                            ▼
                         tb_crimes_stream (+ prob_prisao, predicao, versao_modelo)
                                            │
                         gold_risco_tempo_real · gold_monitoramento_modelo · vw_crimes_unificado
```

**A história em 30 segundos (para o slide 1):** cada ocorrência que chega pelo Pub/Sub é classificada pelo modelo **antes** de ser gravada — o Dataflow pergunta à API "qual a chance desta ocorrência terminar em prisão?" e grava a resposta junto do evento. Uma semana depois, o batch traz da prefeitura o desfecho real, e a gold compara previsão × realidade (monitoramento do modelo). O n8n opera tudo: dispara a ingestão e o gerador, confere a saúde dos serviços e avisa no Telegram, onde também dá para consultar o risco de uma ocorrência.

---

## Contratos (ninguém muda sem avisar o grupo)

**Ambiente:** projeto `pdm-crimes-chicago`, dataset `crimes_chicago`, bucket `crimes-chicago-pdm-2026`, região `us-central1`.

**Chamada do Dataflow à API** — já existe, não muda:
```
POST https://api-prisao-fhp6gfszha-uc.a.run.app/predict/batch
{"ocorrencias": [{"unique_key": "...", "tipo_crime": "...", "local_ocorrencia": "...",
                  "distrito_policial": 3, "data_hora_local_chicago": "2026-10-13T21:14:05",
                  "eh_domestico": false}, ...]}          # até 500 por lote
→ {"versao_modelo": "v1", "total": N, "latencia_ms": ..., "predicoes": [{"unique_key", "prob_prisao",
   "predicao", "limiar", "teve_jogo", "teve_jogo_origem", "id_janela"}, ...]}   # mesma ordem
```

**Novas colunas em `tb_crimes_stream`** (`sql/13_stream_inferencia.sql`, Cleiver):
`prob_prisao FLOAT64` (já existe) · `predicao BOOL` · `teve_jogo BOOL` (já existe, agora preenchido pela API) · `versao_modelo STRING` · `latencia_api_ms FLOAT64` · `_inferido_em TIMESTAMP` · `_status_inferencia STRING` (`ok` | `falha_api`).

**Tabelas/views novas na Gold** (Samuel):
- `gold_risco_tempo_real` (view) — por distrito × hora, últimas 24 h do stream: nº de ocorrências, prob. média de prisão, nº de "alto risco" (prob ≥ 0,5).
- `gold_monitoramento_modelo` (tabela, recalculada pelo W1) — junta a previsão do stream com o `houve_prisao` real que o batch trouxe depois: acurácia, precisão, recall, Brier, por dia e por versão do modelo.
- `ops_execucoes` (tabela) — log de cada execução dos workflows do n8n (workflow, início, fim, status, detalhe). Alimenta o slide de "automação funcionando".

**n8n → GCP:** uma conta de serviço `sa-n8n` com credencial **Google Service Account** no n8n (escopo `cloud-platform`). A chave vive **só** na credencial do n8n — nunca em node, nunca no Git (regra da aula de 13/11). Papéis: BigQuery Data Editor + Job User, Cloud Scheduler Job Runner, Cloud Run Developer (para executar o Job), Dataflow Viewer.

> Por que o n8n não chama a `ingest-chicago` direto: ela exige token de identidade (OIDC), e a credencial do n8n gera token de acesso. Então o n8n **executa o job do Scheduler** pela API do Cloud Scheduler (`jobs/ingest-chicago-diario:run`) e o **Cloud Run Job** do gerador pela API do Cloud Run (`jobs/gerador-replay:run`) — as duas aceitam token de acesso.

**Repositório** (só pastas novas; o resto não mexe):
```
streaming/        (Cleiver)  pipeline.py ganha o passo de inferência; transforms.py e tests/
producer/         (Cleiver)  Dockerfile + deploy do Cloud Run Job gerador-replay
sql/13_*, 14_*    (Cleiver)  colunas de inferência, reprocessamento
sql/20_* … 29_*   (Samuel)   gold_risco_tempo_real, gold_monitoramento_modelo, ops_execucoes
orquestracao/     (Igor)     infra/ (VM + docker-compose + Caddy), workflows/*.json, README.md
orquestracao/workflows/w4_bot_telegram.json  (Vinícius)
api/              (Vinícius) ajustes de escala/resiliência, se precisar
docs/             (Igor)     diagrama, evidências, PDF
```

---

## Cleiver — Streaming + inferência (35% da nota passa por aqui)

1. **`sql/13_stream_inferencia.sql`** — `ALTER TABLE ... ADD COLUMN` das colunas acima (não recria a tabela).
2. **Passo novo no pipeline**, entre `Limpar` e `GravarStream`:
   ```
   Limpar ─► BatchElements(1..100) ─► ChamarAPI (DoFn) ─► Desagrupar ─► GravarStream
   ```
   - `ChamarAPI.setup()`: abre **uma** `requests.Session` por worker (reuso de conexão HTTP/TLS).
   - Manda o lote em `/predict/batch` (não 1 requisição por evento) — é o item "eficiência nas requisições" do critério de código.
   - `timeout` de 10 s; **3 tentativas com backoff exponencial** em 429/5xx/timeout.
   - Se esgotar: o evento **é gravado mesmo assim**, com `prob_prisao` nulo e `_status_inferencia='falha_api'` (nada se perde; o W3 avisa e o `sql/14_reprocessar_falhas.sql` + W2 reclassificam depois).
   - Métricas do Beam (`Metrics.counter`): chamadas, falhas, eventos inferidos — aparecem no painel do Dataflow (print para o slide).
   - URL da API por parâmetro `--api_url` (sem URL fixa no código).
3. **Testes** em `streaming/tests/`: API mockada → sucesso, 5xx com retry, timeout → `falha_api`, ordem do lote preservada.
4. **Gerador como Cloud Run Job** `gerador-replay` (`producer/Dockerfile` + `deploy_job.sh`): mesmo `publisher.py`, parâmetros por variável de ambiente (`CORTE`, `VELOCIDADE`, `DURACAO`, `SUJO`). É o que o n8n dispara.
5. **Template do Dataflow (se der tempo):** Flex Template para o n8n poder subir o job sozinho. Se não der, o job sobe 10 min antes da demo com `run_dataflow.sh` e o W3 confere que ele está `Running`.
6. Atualizar `sql/30_demo_ao_vivo.sql` com as consultas da demo enriquecida (filtro por `_processado_em`).

**Pronto quando:** rodar o gerador e ver em segundos linhas novas em `tb_crimes_stream` **com `prob_prisao` preenchida**, `latencia_api_ms` e zero perda.
**Evidências:** grafo do Dataflow com o passo `ChamarAPI` + contadores; consulta mostrando eventos com predição; latência ponta a ponta (publicação → gravação com predição).

---

## Vinícius — API pronta para o Dataflow + bot no Telegram (frontend)

**API**
1. Confirmar limites para o volume da demo (~10–30 eventos/s em lotes de até 100): `concurrency`, `max-instances`, memória. Medir `/predict/batch` com 100 itens.
2. `deploy.sh --aquecer` no dia (min-instances=1) e `--esfriar` depois.
3. Nada de quebrar o contrato acima — se mudar algo, avisa o Cleiver.

**Bot do Telegram — workflow W4 no n8n**
- Bot criado no @BotFather; token **só** na credencial do n8n.
- `Telegram Trigger` → `Switch` por comando:
  - `/prever THEFT STREET 19` (ou texto livre, se der tempo, com Gemini extraindo os campos como na aula de 27/11) → `HTTP Request` em `/predict` → responde "Probabilidade de prisão: 27% (modelo v1, 21 ms)".
  - `/risco 19` → BigQuery em `gold_risco_tempo_real` → resumo do distrito nas últimas horas.
  - `/status` → mesmo resumo do W3 (saúde dos serviços).
- O mesmo chat recebe os **alertas** do W3.

**Pronto quando:** os três comandos respondem no Telegram e um alerta do W3 chega no chat.
**Evidências:** prints da conversa; `w4_bot_telegram.json` exportado (sem token).

---

## Samuel — Silver/Gold enriquecida + reprocessamento batch (W1) + monitoramento do modelo

1. **W1 — Batch diário (n8n)**, substitui a consulta programada que falha:
   ```
   Schedule (08:00 CT) ─► Cloud Scheduler API: run ingest-chicago-diario
                       ─► Wait / poll até a carga do dia aparecer na bronze
                       ─► BigQuery: MERGE (sql/04_merge_silver.sql)
                       ─► BigQuery: recalcula gold_monitoramento_modelo
                       ─► BigQuery: valida (linhas novas, frescor da silver)
                       ─► grava em ops_execucoes ─► se falhar: alerta no Telegram
   ```
   - Na primeira execução o MERGE precisa olhar desde 19/10 (a silver está parada): rodar uma vez com a janela maior, documentar.
   - Desligar a consulta programada antiga (`merge_silver_crimes_diario`) para não ficar falhando no histórico.
2. **`gold_risco_tempo_real`** (view) e **`gold_monitoramento_modelo`** (tabela) — contratos acima.
   - O monitoramento é a parte "MLOps" que fecha o ciclo: previsão feita em tempo real × desfecho real que chega ~7 dias depois pelo batch.
   - Para a demo ter número: os eventos do replay de outubro já têm desfecho na silver — o monitoramento sai com dados reais.
3. **`vw_crimes_unificado`** passa a expor `prob_prisao` (nulo no batch, preenchido no stream).
4. **W5 (se der tempo):** semanal, compara a métrica do monitoramento com a do treino; se cair além de um limiar, alerta "retreinar".

**Pronto quando:** W1 roda ponta a ponta e a silver volta a estar atualizada; as duas golds respondem.
**Evidências:** execução do W1 no n8n (verde); `gold_monitoramento_modelo` com números; `ops_execucoes`.

---

## Igor — Infra do n8n + saúde/alertas (W3) + disparo (W2) + README, diagrama, slides

1. **VM do n8n** (`orquestracao/infra/`):
   - Compute Engine `e2-small`, `us-central1`, Docker Compose com **n8n + Caddy**.
   - HTTPS automático com domínio `sslip.io` (ex.: `n8n.34-12-34-56.sslip.io`) — o **Telegram Trigger exige HTTPS válido**; sem isso o bot não funciona.
   - Volume persistente para o n8n; usuário dono com senha forte; firewall só 80/443.
   - Conta `sa-n8n` + credencial Google Service Account no n8n (escopo `cloud-platform`). Node `Config` (Edit Fields) com projeto/dataset/região no topo de cada workflow (padrão da aula).
2. **W2 — Disparo do streaming:**
   `Manual / Webhook / Schedule` ─► Dataflow API: há job `crimes-streaming` ativo? ─► se não, alerta (ou sobe o template, se o Cleiver fizer) ─► Cloud Run API: run `gerador-replay` ─► espera ─► BigQuery: conta eventos com predição nos últimos N min ─► grava em `ops_execucoes` ─► manda resumo no Telegram.
   **É o botão da demo.**
3. **W3 — Saúde e alertas (a cada 10 min):**
   API `/health` · Dataflow job ativo? · frescor de `tb_crimes_stream` e da bronze · nº de `falha_api` recentes · último status do W1 → grava em `ops_execucoes` → **alerta no Telegram só quando algo muda de ok → falha**.
4. Exportar todos os workflows em `orquestracao/workflows/*.json` (confere que não há segredo no JSON).
5. **README** (seção nova "Trabalho Final"), **diagrama** atualizado e **slides** (roteiro abaixo).

**Pronto quando:** n8n acessível por HTTPS, W2 dispara o gerador e reporta, W3 rodando a cada 10 min.

---

## Cronograma

| Quando | Cleiver | Vinícius | Samuel | Igor |
|---|---|---|---|---|
| **seg 30/11 noite** | colunas novas; passo ChamarAPI + testes no DirectRunner | criar bot; testar `/predict/batch` com 100 itens | SQL das golds; MERGE de recuperação desde 19/10 | VM + Caddy + n8n no ar; `sa-n8n` e credencial |
| **ter 01/12** | pipeline no Dataflow com inferência; Cloud Run Job do gerador | W4 no n8n (os 3 comandos) | W1 no n8n ponta a ponta | W2 e W3; README e diagrama |
| **ter 01/12, 23h** | **todo o código no GitHub + workflows exportados + prints** | | | |
| **qua 02/12** | ensaio da demo | ensaio | ensaio | slides finais; **entrega até 20h** |
| **sex 04/12, 1 h antes** | sobe o Dataflow | `deploy.sh --aquecer` | confere W1/silver | n8n e VM no ar; abre as abas |

---

## Roteiro da apresentação (10 min)

| Min | Conteúdo | Ao vivo |
|---|---|---|
| 0–1 | Evolução T1 → T2 → Final, numa frase cada | — |
| 1–3 | Diagrama: batch + streaming + serving + orquestração | — |
| 3–6 | **No n8n, clica W2** → gerador publica → Dataflow chama a API → linhas com `prob_prisao` aparecendo no BigQuery | sim |
| 6–7 | `gold_risco_tempo_real` e `gold_monitoramento_modelo` (previsão × realidade) | sim |
| 7–8 | **Telegram:** `/prever` e `/risco`; mostrar um alerta do W3 | sim |
| 8–9 | n8n: histórico de execuções do W1/W3 (`ops_execucoes`) | sim |
| 9–10 | Métricas (latência, volume, falhas = 0) e decisões de projeto | — |

**Plano B:** vídeo curto gravado de cada demo no ensaio de quarta.

## Custos (créditos)
- VM `e2-small`: centavos/dia — pode ficar ligada até 04/12, desliga depois.
- Dataflow: **só ligado em teste e na demo**; drenar depois.
- API: `min-instances=1` só no dia.
- Depois da apresentação: drenar Dataflow, parar VM, `--esfriar` a API, pausar Scheduler.

## Riscos
| Risco | Mitigação |
|---|---|
| Telegram não aceita o webhook (HTTPS) | Caddy + `sslip.io` desde o primeiro dia; testar o Trigger logo |
| API vira gargalo e o Dataflow acumula atraso | lotes de 100, sessão reaproveitada, `min-instances=1`; evento grava mesmo se a API falhar |
| Dataflow não sobe a tempo na sala | subir 1 h antes; W3 confere; vídeo como plano B |
| Credencial vazar no JSON exportado | segredo só em credencial do n8n; revisar o JSON antes do commit |
