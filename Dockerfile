# syntax=docker/dockerfile:1

FROM python:3.11-slim-bookworm AS builder
# Pin to the version printed by `uv --version` on your machine
COPY --from=ghcr.io/astral-sh/uv:0.13.9 /uv /uvx /bin/
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy DBT_SEND_ANONYMOUS_USAGE_STATS=False
WORKDIR /app

# Dependency layer: rebuilt only when pyproject.toml or uv.lock change
RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    uv sync --locked --no-install-project --no-dev --group dashboard

# Project layer: rebuilt on every source change
COPY . /app
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-cache --no-dev --group dashboard && \
    uv run dbt deps --project-dir dbt


FROM python:3.11-slim-bookworm AS runtime
RUN groupadd --system --gid 10001 app \
 && useradd  --system --uid 10001 --gid app --no-create-home app
WORKDIR /app
COPY --from=builder --chown=app:app /app /app
ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    DBT_PROFILES_DIR=/app/dbt \
    HOME=/tmp \
    DBT_SEND_ANONYMOUS_USAGE_STATS=False
RUN mkdir -p /app/data/landing && chown -R 10001:10001 /app/data
USER 10001
ENTRYPOINT ["python", "-m", "capmkt_data_platform.cli"]
CMD ["--help"]

# postgresql 
FROM postgres:16 AS postgres

RUN mkdir -p /psql \
    /var/lib/postgresql/data1 \
    /var/lib/postgresql/data2 \
    /var/lib/postgresql/data3 \
    /var/lib/postgresql/data4 \
    /var/log/postgresql && \
    ln -s /usr/lib/postgresql/16 /psql/16 && \
    chown -R postgres:postgres /var/lib/postgresql /var/log/postgresql

ENV PATH="/psql/16/bin:${PATH}"
