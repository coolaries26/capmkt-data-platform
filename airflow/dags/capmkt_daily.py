"""capmkt_daily: run the pipeline image on Kubernetes, one Pod per step.

Airflow only schedules and coordinates. The work happens in the `capmkt` image,
using the commands that already exist in capmkt_data_platform.cli.

Exit codes of the CLI (see cli.py):
    0   success
    99  NSE has no file for that date (holiday or not published yet)
        -> the task is marked SKIPPED and everything downstream is skipped
    1   failure -> the task fails and Airflow retries it

Prerequisites (in the Airflow venv, with the constraint file for your Airflow version):
    uv pip install apache-airflow-providers-cncf-kubernetes --constraint <constraints URL>
The image tag must be loaded into kind first: kind load docker-image capmkt:<tag> --name capmkt
"""

from datetime import timedelta

import pendulum
from airflow.providers.cncf.kubernetes.operators.pod import KubernetesPodOperator
from airflow.sdk import DAG

# Lives next to this file in airflow/dags/; Airflow puts that folder on the import path.
from capmkt_alerts import notify_failure
from kubernetes.client import models as k8s

NAMESPACE = "capmkt"
KUBE_CONFIG = "/home/alsriva/.kube/config"  # Airflow runs in WSL, outside the cluster
KUBE_CONTEXT = "kind-capmkt"

# Change the tag without editing this file: Admin > Variables > capmkt_image
IMAGE = "{{ var.value.get('capmkt_image', 'capmkt:0.2.0') }}"

# Verify once with `airflow dags test capmkt_daily <date>` that this renders the date you expect.
RUN_DATE = "{{ ds }}"

# Same ConfigMap and Secret the Helm chart and raw manifests use
ENV_FROM = [
    k8s.V1EnvFromSource(config_map_ref=k8s.V1ConfigMapEnvSource(name="capmkt-config")),
    k8s.V1EnvFromSource(secret_ref=k8s.V1SecretEnvSource(name="capmkt-db")),
]

TMP_VOLUME = k8s.V1Volume(name="tmp", empty_dir=k8s.V1EmptyDirVolumeSource())
TMP_MOUNT = k8s.V1VolumeMount(name="tmp", mount_path="/tmp")


def pod_step(
    task_id: str, *, arguments: list[str], cmds: list[str] | None = None, **kwargs
):
    """One pipeline step = one short-lived Pod running the capmkt image."""
    return KubernetesPodOperator(
        task_id=task_id,
        name=f"capmkt-{task_id}".replace("_", "-"),
        namespace=NAMESPACE,
        image=IMAGE,
        image_pull_policy="IfNotPresent",
        cmds=cmds,  # None keeps the image ENTRYPOINT (python -m capmkt_data_platform.cli)
        arguments=arguments,
        env_from=ENV_FROM,
        env_vars={
            # CHECK the real variable name in settings.py (landing directory). Writable scratch space:
            "LANDING_DIR": "/tmp/landing",
            "DBT_TARGET_PATH": "/tmp/dbt-target",
            "DBT_LOG_PATH": "/tmp/dbt-logs",
            "HOME": "/tmp",  # the non-root user has no home directory
            "DBT_SEND_ANONYMOUS_USAGE_STATS": "False",  # no outbound tracking calls from the pod
        },
        volumes=[TMP_VOLUME],
        volume_mounts=[TMP_MOUNT],
        security_context=k8s.V1PodSecurityContext(
            run_as_non_root=True, run_as_user=10001
        ),
        container_resources=k8s.V1ResourceRequirements(
            requests={"cpu": "100m", "memory": "256Mi"},
            limits={"memory": "1Gi"},
        ),
        # Resolve names like nsearchives.nseindia.com as-is first. With the Kubernetes default (ndots:5)
        # a home-network search domain with a wildcard DNS record can hijack the lookup.
        dns_config=k8s.V1PodDNSConfig(
            options=[k8s.V1PodDNSConfigOption(name="ndots", value="1")]
        ),
        in_cluster=False,
        config_file=KUBE_CONFIG,
        cluster_context=KUBE_CONTEXT,
        get_logs=True,
        on_finish_action="delete_pod",
        startup_timeout_seconds=300,
        **kwargs,
    )


with DAG(
    dag_id="capmkt_daily",
    schedule="30 19 * * 1-5",
    start_date=pendulum.datetime(2026, 12, 1, tz="Asia/Kolkata"),
    catchup=False,
    max_active_runs=1,
    default_args={
        "retries": 3,
        "retry_delay": timedelta(minutes=15),
        # Fires once a task has failed for good (after its retries); never breaks the run itself.
        "on_failure_callback": notify_failure,
    },
    tags=["capmkt"],
):
    # 1. Skip the whole run on a day the exchange is closed. Exit 99 = known closed day. An unknown date or a
    #    missing calendar exits 0, so a stale calendar never stops the pipeline.
    check_trading_day = pod_step(
        "check_trading_day",
        arguments=["is-trading-day", "--date", RUN_DATE],
        skip_on_exit_code=99,
    )
    ingest_delivery = pod_step(
        "ingest_sec_bhavdata_full",
        arguments=["ingest", "--dataset", "sec_bhavdata_full", "--date", RUN_DATE],
    )

    # 2. Download (if needed), parse and load one trade date. Exit 99 = no file published -> skip the rest.
    ingest = pod_step(
        "ingest",
        arguments=["ingest", "--dataset", "bhavcopy_cm", "--date", RUN_DATE],
        skip_on_exit_code=99,
    )

    # 3. Generate synthetic trades for RUN_DATE with ~2% controlled breaks
    generate_trades = pod_step(
        "generate_trades",
        arguments=[
            "generate-trades",
            "--batch-id",
            f"daily-{RUN_DATE}",
            "--trade-date",
            RUN_DATE,
            "--trades-per-day",
            "50",
        ],
    )

    # 4. Seeds, models, snapshot and ALL tests; the test results are stored in monitoring.dq_test_results.
    dbt_build = pod_step(
        "dbt_build",
        cmds=["dbt"],
        arguments=["build", "--project-dir", "dbt"],
    )

    # 5. Fold what was observed (loads, and days with no file) back into ref.trading_calendar. It also runs after a
    #    skipped day (none_failed), because a no-file day on an unlisted date is exactly what it must learn from.
    refresh_calendar = pod_step(
        "refresh_calendar",
        arguments=["load-calendar"],
        trigger_rule="none_failed",
    )

(
    check_trading_day
    >> [ingest, ingest_delivery]
    >> generate_trades
    >> dbt_build
    >> refresh_calendar
)
# check_trading_day >> ingest >> generate_trades >> dbt_build >> refresh_calendar
# check_trading_day >> ingest >> dbt_build >> refresh_calendar
