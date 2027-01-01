-- Create role if not exist initial setup / creating dbt from clean db
DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_catalog.pg_roles WHERE rolname = 'capmkt'
    ) THEN
        CREATE ROLE capmkt;
        ALTER ROLE capmkt WITH SUPERUSER INHERIT CREATEROLE CREATEDB LOGIN REPLICATION BYPASSRLS PASSWORD 'SCRAM-SHA-256$4096:1NgKmZBiFk1qZBJW7HnsLQ==$zmjGG5CCQ+nFXiyf6Gppn8yTpyRBaoiO2bzV/DCoVHw=:slbnIY+T7AZDMqWIC9wR6yPl1Kz5NpT1PHdklwyS/jc=';
    END IF;
END
$do$;
DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_catalog.pg_roles WHERE rolname = 'ci'
    ) THEN
        CREATE ROLE ci with password 'ci';
        ALTER ROLE ci WITH SUPERUSER INHERIT CREATEROLE CREATEDB LOGIN REPLICATION ;
    END IF;
END
$do$;


-- Create application database
CREATE DATABASE capmkt       OWNER capmkt;
-- Create airflow database 
CREATE DATABASE airflow_meta OWNER capmkt;   -- Airflow's own metadata DB
