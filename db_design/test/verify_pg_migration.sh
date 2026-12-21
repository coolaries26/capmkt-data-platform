#!/usr/bin/env bash
set -euo pipefail

POD="postgres-0"
NS="capmkt"

echo "=========================================================="
echo "1. POD & BINARY PATH CHECK (/psql/16)"
echo "=========================================================="
kubectl get pod "$POD" -n "$NS" -o wide
kubectl exec "$POD" -n "$NS" -- /psql/16/bin/postgres --version

echo ""
echo "=========================================================="
echo "2. MOUNTED VOLUMES & PERMISSIONS (data1-data4 + logs)"
echo "=========================================================="
kubectl exec "$POD" -n "$NS" -- df -h /var/lib/postgresql/data \
  /var/lib/postgresql/data1 /var/lib/postgresql/data2 \
  /var/lib/postgresql/data3 /var/lib/postgresql/data4 \
  /var/log/postgresql
kubectl exec "$POD" -n "$NS" -- sh -c 'ls -ld /var/lib/postgresql/data* /var/lib/postgresql/data*/ts /var/log/postgresql /etc/postgresql/ssl/..data/server.key'

echo ""
echo "=========================================================="
echo "3. CONFIG FILES & HARDENING PARAMETERS (postgresql.conf)"
echo "=========================================================="
kubectl exec "$POD" -n "$NS" -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "
SELECT name, setting, unit, source
FROM pg_settings
WHERE name IN (
  '\''config_file'\'', '\''hba_file'\'',
  '\''shared_buffers'\'', '\''effective_cache_size'\'', '\''work_mem'\'', '\''maintenance_work_mem'\'',
  '\''wal_level'\'', '\''max_wal_size'\'', '\''min_wal_size'\'', '\''wal_compression'\'',
  '\''autovacuum'\'', '\''autovacuum_max_workers'\'', '\''autovacuum_vacuum_scale_factor'\'',
  '\''ssl'\'', '\''ssl_min_protocol_version'\'', '\''password_encryption'\'',
  '\''logging_collector'\'', '\''log_directory'\'', '\''log_rotation_age'\'', '\''log_rotation_size'\''
)
ORDER BY name;
"'

echo ""
echo "=========================================================="
echo "4. PG_HBA RULES & SSL ENFORCEMENT TEST"
echo "=========================================================="
kubectl exec "$POD" -n "$NS" -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "
SELECT line_number, type, database, user_name, address, auth_method
FROM pg_hba_file_rules
ORDER BY line_number;
"'

echo "--- Testing TCP connection WITHOUT SSL (Expected: REJECTED) ---"
kubectl exec "$POD" -n "$NS" -- sh -c 'PGSSLMODE=disable PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT 1;"' 2>&1 || true

echo "--- Testing TCP connection WITH SSL (Expected: TLSv1.2/TLSv1.3 active) ---"
kubectl exec "$POD" -n "$NS" -- sh -c 'PGSSLMODE=require PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT version, cipher FROM pg_stat_ssl WHERE pid = pg_backend_pid();"'

echo ""
echo "=========================================================="
echo "5. TABLESPACES (ts_data1 - ts_data4)"
echo "=========================================================="
kubectl exec "$POD" -n "$NS" -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "
SELECT spcname AS tablespace_name,
       pg_catalog.pg_get_userbyid(spcowner) AS owner,
       pg_catalog.pg_tablespace_location(oid) AS location,
       pg_size_pretty(pg_tablespace_size(oid)) AS size
FROM pg_tablespace
ORDER BY spcname;
"'

echo ""
echo "=========================================================="
echo "6. LOG ROTATION & ACTIVE LOG FILES"
echo "=========================================================="
kubectl exec "$POD" -n "$NS" -- ls -lh /var/log/postgresql/

echo ""
echo "=========================================================="
echo "7. EXACT ROW COUNTS (APP DB & AIRFLOW_META)"
echo "=========================================================="
echo "--- App DB ($PGDATABASE) ---"
kubectl exec "$POD" -n "$NS" -- sh -c '
PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "
SELECT format(
  '\''SELECT %L , count(*) FROM %I.%I;'\'',
  table_schema || '\''.'\'' || table_name,
  table_schema,
  table_name
)
FROM information_schema.tables
WHERE table_schema NOT IN ('\''pg_catalog'\'', '\''information_schema'\'')
  AND table_type = '\''BASE TABLE'\''
ORDER BY table_schema, table_name;
" | PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At
'

echo "--- Airflow Metadata DB (airflow_meta) ---"
kubectl exec "$POD" -n "$NS" -- sh -c '
PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d airflow_meta -At -c "
SELECT format(
  '\''SELECT %L,  count(*) FROM %I.%I;'\'',
  table_schema || '\''.'\'' || table_name,
  table_schema,
  table_name
)
FROM information_schema.tables
WHERE table_schema NOT IN ('\''pg_catalog'\'', '\''information_schema'\'')
  AND table_type = '\''BASE TABLE'\''
ORDER BY table_schema, table_name;
" | PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d airflow_meta -At
'
