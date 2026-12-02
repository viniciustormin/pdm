# Infra do n8n

O n8n roda numa VM do Compute Engine, em Docker, com o Caddy na frente para o HTTPS (o Telegram só entrega webhooks para URLs HTTPS).

| Peça | Escolha | Motivo |
|---|---|---|
| VM | `n8n-vm`, `e2-small`, Debian 12, 20 GB, `us-central1-a` | Sempre ligada (o W3 roda a cada 10 min) e acessível de fora |
| IP | Reservado (`n8n-ip`) | O IP efêmero muda ao reiniciar e quebraria a URL e o webhook |
| Domínio | `34-134-17-245.sslip.io` | O certificado exige um nome; o sslip.io resolve o nome para o IP, sem comprar domínio |
| Firewall | Só `tcp:80,443` para a tag `n8n-web` | A porta 5678 do n8n **não** é exposta: só o Caddy fala com ele, pela rede do Docker |
| Identidade da VM | Nenhuma (`--no-service-account --no-scopes`) | A VM não tem poder no projeto; quem acessa o GCP é a `sa-n8n`, pela credencial do n8n |
| Volumes | `n8n_data`, `caddy_data` | Workflows/credenciais e certificados sobrevivem à recriação dos contêineres |

## Criar do zero

```bash
# Cloud Shell
export PROJECT_ID=$(gcloud config get-value project); export REGION=us-central1; export ZONE=us-central1-a
gcloud services enable compute.googleapis.com
gcloud compute addresses create n8n-ip --region=$REGION
export N8N_IP=$(gcloud compute addresses describe n8n-ip --region=$REGION --format='get(address)')
gcloud compute firewall-rules create n8n-web --allow=tcp:80,tcp:443 --target-tags=n8n-web
gcloud compute instances create n8n-vm --zone=$ZONE --machine-type=e2-small \
  --image-family=debian-12 --image-project=debian-cloud --boot-disk-size=20GB \
  --address=$N8N_IP --tags=n8n-web --no-service-account --no-scopes

# Na VM (gcloud compute ssh n8n-vm --zone=$ZONE)
curl -fsSL https://get.docker.com | sudo sh
mkdir -p ~/n8n && cd ~/n8n          # copie docker-compose.yml e Caddyfile desta pasta
cp .env.example .env                # preencha N8N_HOST e N8N_ENCRYPTION_KEY; chmod 600 .env
sudo docker compose up -d
```

Abra `https://<N8N_HOST>` e crie a conta de dono **imediatamente** (a primeira pessoa a abrir vira dona).

## Conta de serviço `sa-n8n`

Identidade do n8n no Google Cloud, com papéis mínimos:

| Papel | Uso |
|---|---|
| `bigquery.jobUser`, `bigquery.dataViewer` | Consultas (contagens, frescor, gold) |
| `bigquery.dataEditor` | Escrita do W1 (MERGE na silver e log de execuções) |
| `dataflow.viewer` | Ver se o job de streaming está ativo |
| `run.viewer`, `run.invoker` | Ver e disparar serviços/jobs do Cloud Run |
| `run.developer` (no job `gerador-replay`) | Executar o gerador sobrescrevendo `DURACAO` |
| `cloudscheduler.jobRunner` | Disparar a ingestão pelo Scheduler |

```bash
gcloud iam service-accounts create sa-n8n --display-name="n8n orquestrador"
gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:sa-n8n@$PROJECT_ID.iam.gserviceaccount.com" --role=<papel> --condition=None
```

A chave JSON é criada uma vez e colada **só** na credencial *Google Service Account API* do n8n (*Set up for use in HTTP Request node* ligado, escopo `https://www.googleapis.com/auth/cloud-platform`). Ela nunca vai para o Git nem para dentro de nodes de workflow, e o arquivo é apagado depois de colado.

## Operação e custo

- Parar a VM depois da apresentação: `gcloud compute instances stop n8n-vm --zone=us-central1-a`.
- Despublicar o W3 quando não precisar dele: o `/health` a cada 10 min mantém a API acordada.
- Backup: exporte os workflows (JSON) para `orquestracao/workflows/`; o volume `n8n_data` guarda o resto.
