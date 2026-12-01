# Gerador de eventos do streaming, empacotado como Cloud Run Job (disparado pelo n8n).
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY publisher.py entrypoint.sh ./
# 0755 explicito: o modo do arquivo no host (ex.: 600) nao pode quebrar o usuario nao-root
RUN chmod 0755 entrypoint.sh && chmod 0644 publisher.py requirements.txt && useradd --create-home --uid 10001 gerador
USER gerador

# Padroes da demo: replay a partir de 13/10 (dias que ainda nao passaram pelo stream),
# 3 dias simulados por minuto, 5% de eventos invalidos, para depois de 3 minutos.
ENV CORTE=2026-10-13 VELOCIDADE=4320 SUJO=0.05 DURACAO=180

ENTRYPOINT ["./entrypoint.sh"]
