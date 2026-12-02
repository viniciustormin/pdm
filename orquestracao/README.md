# Orquestração (n8n)

Instância: `https://34-134-17-245.sslip.io` (n8n 2.49, Community).

O n8n é a camada que **opera** o pipeline: dispara o gerador e o batch, vigia a saúde dos serviços e avisa no Telegram. Ele não processa dados; o processamento fica no Dataflow, na API e no BigQuery. Se o n8n cair, o que já está rodando continua, mas perdem-se o botão da demo, os alertas e o bot.

| Workflow | Papel | Arquivo | Responsável |
|---|---|---|---|
| W1 | Batch orquestrado (ingestão → MERGE na silver → monitoramento → log) | `workflows/w1_*.json` | Samuel |
| W2 | Disparo do streaming (botão da demo) | `workflows/w2_disparo_streaming.json` | Igor |
| W3 | Saúde dos serviços a cada 10 min, com alerta | `workflows/w3_saude_10min.json` | Igor |
| W4 | Bot do Telegram (`/prever`, `/risco`, `/status`) | `workflows/w4_bot_telegram.json` | Vinícius |

A VM, o HTTPS e a conta de serviço do n8n estão documentados em [`infra/README.md`](infra/README.md).

## W2 — Disparo do streaming (`workflows/w2_disparo_streaming.json`)

É o "botão da demo": confere se o Dataflow está ativo, solta eventos pelo gerador, espera o pipeline processar e resume quantos eventos novos foram classificados pela API.

```
Manual Trigger → Config → Dataflow ativo? ──não──→ Telegram ("Dataflow desligado")
                                  │sim
                                  ▼
            Contagem antes (BigQuery) → Dispara gerador (Cloud Run Job) → Wait 150 s
                                  → Contagem depois (BigQuery) → Resumo → Telegram
```

- **Dataflow ativo?** `GET` na API do Dataflow com `filter=ACTIVE`; o IF procura um job `crimes-streaming-*`.
- **Contagem antes/depois:** `COUNT(*)`, `COUNTIF(_status_inferencia = 'ok')` e `COUNTIF(_status_inferencia = 'falha_api')` na `tb_crimes_stream`. A diferença entre as duas contagens é o número de eventos novos com predição.
- **Dispara gerador:** `POST .../jobs/gerador-replay:run` com `DURACAO=90` sobrescrita no corpo, para a rodada durar ~90 s. Exige o papel `run.developer` da `sa-n8n` no job.
- **Wait 150 s:** 90 s do gerador + partida do job + folga para o Dataflow terminar os lotes.
- **Tratamento de erros:** a saída de erro do node `Dispara gerador` avisa no Telegram em vez de encerrar em silêncio.
- **Telegram:** só o node *Send Message*. O Telegram aceita um webhook por bot, e ele é do W4 (nunca usar *Telegram Trigger* neste workflow).
- O `chat_id` fica num único node `Config`, para trocar de chat sem editar os demais nodes.

## W3 — Saúde a cada 10 minutos (`workflows/w3_saude_10min.json`)

```
Schedule 10 min → Config → API health → Dataflow ativo → Métricas BQ → Avalia (Code) → Enviar? → Telegram
```

| Verificação | Como | Considerado problema quando |
|---|---|---|
| API | `GET /health` (timeout 30 s, erro vira dado) | status ≠ 200 ou sem resposta |
| Dataflow | API do Dataflow, `filter=ACTIVE` | nenhum job `crimes-streaming-*` ativo |
| Falhas de inferência | `_status_inferencia = 'falha_api'` na última hora (`_processado_em`) | ≥ 1 |
| Frescor do batch | horas desde o `MAX(_ingested_at)` da bronze | > 30 h |

**Alerta só na mudança de estado.** O node `Avalia` guarda, em `$getWorkflowStaticData`, a lista de **tipos** de problema da execução anterior. Só envia mensagem quando essa lista muda: um alerta quando algo quebra e um aviso "tudo normal novamente" quando volta ao normal. Assim um serviço fora do ar não gera uma mensagem a cada 10 minutos. O estado só persiste em execuções de produção (workflow publicado).

**Custo.** O `GET /health` a cada 10 min mantém uma instância da API acordada, o que anula o `api/deploy.sh --esfriar`. Publique o W3 durante os testes e a demo e despublique depois.

## W4 — Bot do Telegram (`workflows/w4_bot_telegram.json`)

Bot: [@pdm_crimes_chicago_bot](https://t.me/pdm_crimes_chicago_bot). Responsável: Vinícius.

| Comando | O que faz | Fonte |
|---|---|---|
| `/prever TIPO LOCAL DISTRITO` | Probabilidade de prisão para um crime hipotético agora (horário de Chicago, `eh_domestico=false`). Use `_` no lugar de espaço: `/prever MOTOR_VEHICLE_THEFT PARKING_LOT 12` | `POST /predict` da `api-prisao` |
| `/risco DISTRITO` | Ocorrências, probabilidade média, alto risco (prob ≥ 0,5) e 3 tipos mais frequentes nas últimas 24 h do streaming | BigQuery `tb_crimes_stream` (janela por `_processado_em`, pois o stream é replay de outubro) |
| `/status` | API no ar, job Dataflow ativo, frescor do streaming, falhas da API na última hora, última carga batch | `GET /health`, API do Dataflow, BigQuery |
| `/start`, `/ajuda` | Lista de comandos | — |

Fluxo: Telegram Trigger → Config (URL da API, projeto, dataset, região) → Ler comando (valida; distrito 1–31) → Rota (Switch) → um ramo por comando → Responder (Telegram, `parse_mode` HTML com escape, sem atribuição do n8n).

### Importar e ligar

1. Importe o JSON no n8n (ele não traz credenciais).
2. Crie duas credenciais e associe aos nós:
   - **Telegram API** (token do @BotFather) → nós *Telegram Trigger* e *Responder*.
   - **Google Service Account** (`sa-n8n@pdm-crimes-chicago.iam.gserviceaccount.com`, com *Set up for use in HTTP Request node* ligado e escopo `https://www.googleapis.com/auth/cloud-platform`) → *Consultar risco*, *Frescor dos dados* e *Dataflow ativo?*. A conta precisa de BigQuery Data Viewer, BigQuery Job User e Dataflow Viewer.
3. Publique o workflow.

Token e chave **nunca** vão para o repositório: ficam só nas credenciais do n8n.

### Antes da demo

A API não tem instância mínima (cold start ≈ 22 s). Rode `api/deploy.sh --aquecer` antes e `--esfriar` depois; o nó da API espera até 30 s.

### Evidências

`docs/evidencias/w4_*.jpg`: chat com `/ajuda`, `/prever` (baixo e alto risco), `/risco`, `/status`, tratamento de distrito inválido, e o workflow no n8n.
