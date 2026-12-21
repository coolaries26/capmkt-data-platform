kubectl -n capmkt exec postgres-0 -- sh -c '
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
' > post_migration_counts.txt

cat post_migration_counts.txt