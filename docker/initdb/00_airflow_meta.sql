-- The container already creates POSTGRES_USER and POSTGRES_DB. Only add what is missing.
-- The grants need a capmkt role (CI connects as a different user).
DO $do$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'capmkt') THEN
        CREATE ROLE capmkt NOLOGIN;
    END IF;
END
$do$;

-- Airflow's own metadata DB
SELECT 'CREATE DATABASE airflow_meta OWNER capmkt'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'airflow_meta')\gexec
