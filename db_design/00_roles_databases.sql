CREATE ROLE capmkt WITH LOGIN PASSWORD 'change_me';
CREATE DATABASE capmkt       OWNER capmkt;
CREATE DATABASE airflow_meta OWNER capmkt;   -- Airflow's own metadata DB
CREATE DATABASE capmkt_test  OWNER capmkt;
-- psql -h localhost -U postgres -c "CREATE DATABASE capmkt_test OWNER capmkt;"
-- for f in db_design/0[1-5]*.sql; do
--  psql -h localhost -U capmkt -d capmkt_test -v ON_ERROR_STOP=1 -f "$f"
-- done