from datetime import timedelta
import pendulum
from airflow.sdk import DAG
from airflow.providers.standard.operators.bash import BashOperator

PROJECT = "/home/alsriva/projects/capmkt-data-platform"
ENV = f"cd {PROJECT} && set -a && source .env && set +a && "
PY = f"{PROJECT}/.venv/bin/python"
DBT = f"{PROJECT}/.venv/bin/dbt"
DS = "{{ ds }}"

with DAG(
    dag_id="capmkt_daily",
    schedule="30 19 * * 1-5",
    start_date=pendulum.datetime(2026, 11, 9, tz="Asia/Kolkata"),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 3, "retry_delay": timedelta(minutes=15)},
    tags=["capmkt"],
) as dag:
    # exit code 99 = "not a trading day" → BashOperator marks the task skipped, downstream skipped
    is_trading_day = BashOperator(
        task_id="is_trading_day",
        bash_command=ENV + f"{PY} -m capmkt_data_platform.cli is_trading_day --date {DS}",
    )
    ingest = BashOperator(
        task_id="ingest_bhavcopy",
        bash_command=ENV
        + f"{PY} -m capmkt.cli ingest --dataset bhavcopy_cm --date {DS}",
    )
    snapshot = BashOperator(
        task_id="dbt_snapshot", bash_command=ENV + f"{DBT} snapshot --project-dir dbt"
    )
    build = BashOperator(
        task_id="dbt_build", bash_command=ENV + f"{DBT} build --project-dir dbt"
    )
    dq = BashOperator(
        task_id="dq_summary",
        bash_command=ENV + f"{PY} -m capmkt.cli dq-summary --date {DS}",
    )

    is_trading_day >> ingest >> snapshot >> build >> dq
