# syntax=docker/dockerfile:1
# Образ API. Шари йдуть від того, що змінюється рідко, до того, що змінюється часто.
FROM python:3.11-slim

# Без .pyc на диску, вивід Python одразу в журнал контейнера, pip без кешу й без перевірки версії
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

# Окремий користувач: якщо застосунок зламають, нападник не отримає root у контейнері
RUN useradd --create-home --uid 10001 app

# Спершу лише список залежностей: зміна коду не перевстановлює пакети — шар береться з кешу
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Потім код. Що не потрапляє в образ (.git, .env, tests, .venv…) — див. .dockerignore
COPY --chown=app:app . .

USER app
EXPOSE 8000

# Exec-форма: uvicorn — головний процес (PID 1) і сам отримує SIGTERM від `docker stop`.
# 0.0.0.0 — приймати запити ззовні контейнера, а не лише з нього самого.
# Конфігурація — тільки змінні середовища: той самий образ для будь-якого оточення.
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
