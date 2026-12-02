#!/usr/bin/env bash
# Gera o template classico do streaming no GCS (rodar no Cloud Shell, de dentro de streaming/,
# com o venv do Beam). Depois o job sobe por uma chamada REST (n8n) ou por run_template.sh.
# Template classico e nao Flex: as imagens base do launcher Flex nao descompactavam no Cloud Build
# ("invalid tar header"), e o classico nao precisa de imagem Docker.
# Os parametros (api_url, tamanho do lote...) ficam gravados no template: para mudar, gere de novo.
set -euo pipefail
PROJECT=pdm-crimes-chicago
REGION=us-central1
BUCKET=crimes-chicago-pdm-2026
TEMPLATE="gs://$BUCKET/dataflow/templates/crimes-streaming"
SA_DF="sa-dataflow@$PROJECT.iam.gserviceaccount.com"
SA_N8N="sa-n8n@$PROJECT.iam.gserviceaccount.com"
API_URL=${API_URL:-https://api-prisao-fhp6gfszha-uc.a.run.app}

python3 pipeline.py \
  --runner DataflowRunner --project "$PROJECT" --region "$REGION" \
  --template_location "$TEMPLATE" \
  --temp_location "gs://$BUCKET/dataflow/temp" \
  --staging_location "gs://$BUCKET/dataflow/staging" \
  --setup_file ./setup.py \
  --api_url "$API_URL" --tamanho_lote 100

# O n8n sobe e drena o job: Dataflow Developer + permissao de agir como sa-dataflow
if gcloud iam service-accounts describe "$SA_N8N" >/dev/null 2>&1; then
  gcloud projects add-iam-policy-binding "$PROJECT" --member "serviceAccount:$SA_N8N" \
    --role roles/dataflow.developer --condition=None --quiet >/dev/null
  gcloud iam service-accounts add-iam-policy-binding "$SA_DF" --member "serviceAccount:$SA_N8N" \
    --role roles/iam.serviceAccountUser --quiet >/dev/null
  echo ">> sa-n8n pode subir/drenar o streaming pelo template"
fi
echo ">> template: $TEMPLATE"
