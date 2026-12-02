#!/usr/bin/env bash
# Sobe o streaming a partir do template (mesma chamada que o n8n faz por REST).
set -euo pipefail
PROJECT=pdm-crimes-chicago
REGION=us-central1
BUCKET=crimes-chicago-pdm-2026
gcloud dataflow jobs run "crimes-streaming-$(date +%Y%m%d-%H%M)" \
  --project "$PROJECT" --region "$REGION" \
  --gcs-location "gs://$BUCKET/dataflow/templates/crimes-streaming" \
  --service-account-email "sa-dataflow@$PROJECT.iam.gserviceaccount.com" \
  --staging-location "gs://$BUCKET/dataflow/temp" \
  --max-workers 1 --worker-machine-type n1-standard-1 \
  --enable-streaming-engine
