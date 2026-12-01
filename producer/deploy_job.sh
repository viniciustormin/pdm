#!/usr/bin/env bash
# Publica o gerador de eventos como Cloud Run Job (rodar no Cloud Shell, dentro de producer/).
#
#   bash deploy_job.sh                      # cria/atualiza o job
#   gcloud run jobs execute gerador-replay --region us-central1 --wait
#   gcloud run jobs execute gerador-replay --region us-central1 \
#     --update-env-vars CORTE=2026-11-01,DURACAO=120      # parametros so desta execucao
#
# O n8n dispara o mesmo job pela API do Cloud Run:
#   POST https://run.googleapis.com/v2/projects/pdm-crimes-chicago/locations/us-central1/jobs/gerador-replay:run
set -euo pipefail
PROJECT=pdm-crimes-chicago
REGION=us-central1
SA=sa-gerador@${PROJECT}.iam.gserviceaccount.com

# Conta do job: so pode publicar no topico (permissao minima)
gcloud iam service-accounts describe "$SA" --project "$PROJECT" >/dev/null 2>&1 || {
  gcloud iam service-accounts create sa-gerador --project "$PROJECT" \
    --display-name="Gerador de eventos (Cloud Run Job)"
  sleep 5
}
gcloud pubsub topics add-iam-policy-binding crimes-eventos --project "$PROJECT" \
  --member="serviceAccount:$SA" --role=roles/pubsub.publisher >/dev/null

gcloud run jobs deploy gerador-replay \
  --project "$PROJECT" --region "$REGION" \
  --source . \
  --service-account "$SA" \
  --tasks 1 --max-retries 0 --task-timeout 30m \
  --cpu 1 --memory 512Mi

# Quem orquestra (n8n) precisa poder executar o job, inclusive com parametros novos
if gcloud iam service-accounts describe "sa-n8n@${PROJECT}.iam.gserviceaccount.com" \
     --project "$PROJECT" >/dev/null 2>&1; then
  gcloud run jobs add-iam-policy-binding gerador-replay --project "$PROJECT" --region "$REGION" \
    --member="serviceAccount:sa-n8n@${PROJECT}.iam.gserviceaccount.com" \
    --role=roles/run.developer >/dev/null
  echo ">> sa-n8n pode executar o gerador-replay"
else
  echo ">> sa-n8n ainda nao existe: rode este script de novo depois que o Igor cria-la"
fi
echo ">> pronto: gcloud run jobs execute gerador-replay --region $REGION --wait"
