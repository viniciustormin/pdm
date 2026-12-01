#!/bin/sh
# Ponto de entrada do Cloud Run Job gerador-replay.
# Os parametros vem de variaveis de ambiente, para o n8n (ou o console) poder
# muda-los a cada execucao sem rebuild: gcloud run jobs execute ... --update-env-vars
set -eu
set -- --projeto "${PROJETO:-pdm-crimes-chicago}" \
       --topico "${TOPICO:-crimes-eventos}" \
       --corte "${CORTE:-2026-10-13}" \
       --velocidade "${VELOCIDADE:-4320}" \
       --sujo "${SUJO:-0.05}"
[ -n "${FIM:-}" ] && set -- "$@" --fim "$FIM"
[ -n "${DURACAO:-}" ] && set -- "$@" --duracao "$DURACAO"
echo "gerador-replay: $*"
exec python publisher.py "$@"
