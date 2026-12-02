# Orquestração (n8n)

Instância: `https://34-134-17-245.sslip.io` (n8n 2.49, Community).

## W4 — Bot do Telegram (`workflows/w4_bot_telegram.json`)

Bot: [@pdm_crimes_chicago_bot](https://t.me/pdm_crimes_chicago_bot). Responsável: Vinícius.

| Comando | O que faz | Fonte |
|---|---|---|
| `/prever TIPO LOCAL DISTRITO` | Probabilidade de prisão para um crime hipotético agora (horário de Chicago, `eh_domestico=false`). Use `_` no lugar de espaço: `/prever MOTOR_VEHICLE_THEFT PARKING_LOT 12` | `POST /predict` da `api-prisao` |
| `/risco DISTRITO` | Ocorrências, probabilidade média, alto risco (prob ≥ 0,5) e 3 tipos mais frequentes nas últimas 24 h do streaming | BigQuery `gold_risco_tempo_real` (view do Samuel, distrito × hora × tipo nas últimas 24 h do streaming; consulta em `sql/26_bot_risco_distrito.sql`) |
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

`docs/evidencias/w4_*.jpg`: chat com `/ajuda`, `/prever` (baixo e alto risco), `/risco`, `/status`, tratamento de distrito inválido, alertas do W2/W3 chegando no mesmo chat, `/risco` lendo a gold (inclusive distrito sem dados) e o workflow no n8n.

### Cuidado com NULL no nó do BigQuery

Com a consulta do `/risco` devolvendo NULL (distrito sem ocorrências, ex.: 13), a execução no n8n ficou presa em "Running" e o bot não respondeu. Com `IFNULL` em todas as colunas da saída, respondeu na hora. Vale para qualquer consulta usada em nó do BigQuery no n8n: não devolver NULL.

