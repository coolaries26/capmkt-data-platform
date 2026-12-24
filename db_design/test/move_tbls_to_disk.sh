kubectl -n capmkt exec -i postgres-0 -- sh -c '
PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
  -c "CREATE TABLESPACE ts_data1 LOCATION '\''/var/lib/postgresql/data1'\'';" \
  -c "CREATE TABLESPACE ts_data2 LOCATION '\''/var/lib/postgresql/data2'\'';" \
  -c "CREATE TABLESPACE ts_data3 LOCATION '\''/var/lib/postgresql/data3'\'';" \
  -c "CREATE TABLESPACE ts_data4 LOCATION '\''/var/lib/postgresql/data4'\'';"
'

kubectl -n capmkt exec -i postgres-0 -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <<'EOF'
-- 1. Verify tablespaces exist and check current layout
SELECT spcname, pg_tablespace_location(oid) FROM pg_tablespace WHERE spcname LIKE 'ts_data%';

-- 2. Move raw.bhavcopy_cm_* partitions round-robin across ts_data1..ts_data4
DO $$
DECLARE
    r RECORD;
    ts_list TEXT[] := ARRAY['ts_data1', 'ts_data2', 'ts_data3', 'ts_data4'];
    idx INT := 0;
    target_ts TEXT;
BEGIN
    FOR r IN
        SELECT schemaname, tablename
        FROM pg_tables
        WHERE schemaname = 'raw'
          AND tablename LIKE 'bhavcopy_cm_%'
        ORDER BY tablename
    LOOP
        target_ts := ts_list[(idx % 4) + 1];
        RAISE NOTICE 'Moving %.% -> %', r.schemaname, r.tablename, target_ts;
        EXECUTE format('ALTER TABLE %I.%I SET TABLESPACE %I;', r.schemaname, r.tablename, target_ts);
        idx := idx + 1;
    END LOOP;
END $$;

-- 3. Move partitioned parent default tablespace (for future partitions)
ALTER TABLE IF EXISTS raw.bhavcopy_cm SET TABLESPACE ts_data1;

-- 4. Move core.* tables round-robin across ts_data1..ts_data4
DO $$
DECLARE
    r RECORD;
    ts_list TEXT[] := ARRAY['ts_data1', 'ts_data2', 'ts_data3', 'ts_data4'];
    idx INT := 0;
    target_ts TEXT;
BEGIN
    FOR r IN
        SELECT schemaname, tablename
        FROM pg_tables
        WHERE schemaname = 'core'
        ORDER BY tablename
    LOOP
        target_ts := ts_list[(idx % 4) + 1];
        RAISE NOTICE 'Moving %.% -> %', r.schemaname, r.tablename, target_ts;
        EXECUTE format('ALTER TABLE %I.%I SET TABLESPACE %I;', r.schemaname, r.tablename, target_ts);
        idx := idx + 1;
    END LOOP;
END $$;

-- 5. Move all indexes in raw and core across ts_data1..ts_data4
DO $$
DECLARE
    r RECORD;
    ts_list TEXT[] := ARRAY['ts_data1', 'ts_data2', 'ts_data3', 'ts_data4'];
    idx INT := 0;
    target_ts TEXT;
BEGIN
    FOR r IN
        SELECT schemaname, indexname
        FROM pg_indexes
        WHERE schemaname IN ('raw', 'core')
        ORDER BY schemaname, indexname
    LOOP
        target_ts := ts_list[(idx % 4) + 1];
        RAISE NOTICE 'Moving index %.% -> %', r.schemaname, r.indexname, target_ts;
        EXECUTE format('ALTER INDEX %I.%I SET TABLESPACE %I;', r.schemaname, r.indexname, target_ts);
        idx := idx + 1;
    END LOOP;
END $$;

-- 6. Update planner statistics after physical block relocation
ANALYZE;
EOF
