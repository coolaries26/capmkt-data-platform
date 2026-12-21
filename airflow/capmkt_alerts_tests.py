"""capmkt_alert_test: trigger this DAG by hand to check alerting end to end. It never touches data.

  send_test_alert    sends a message on the channel(s) in ALERT_CHANNEL (the same code the real alerts use)
  fail_on_purpose    fails on purpose, so the real on_failure_callback runs and you get the FAILURE alert

In the Airflow UI: open capmkt_alert_test, press Trigger. Expect two messages on your phone: a test message, and a
"capmkt FAILED: capmkt_alert_test" message. The failed run is the point of the test; delete it afterwards if you like.
"""

import pendulum
from airflow.sdk import DAG, task
from capmkt_alerts import notify_failure, send_alert

with DAG(
    dag_id="capmkt_alert_test",
    schedule=None,  # manual trigger only
    start_date=pendulum.datetime(2026, 1, 1, tz="Asia/Kolkata"),
    catchup=False,
    default_args={"retries": 0, "on_failure_callback": notify_failure},
    tags=["capmkt", "alerts", "manual"],
):

    @task
    def send_test_alert() -> None:
        delivered = send_alert("capmkt test alert, triggered from the Airflow UI")
        print(
            "delivered"
            if delivered
            else "NOT delivered: check ALERT_CHANNEL and the channel's variables in ~/airflow/alerts.env"
        )

    @task
    def fail_on_purpose() -> None:
        raise RuntimeError("deliberate failure to test the failure alert")

    send_test_alert() >> fail_on_purpose()
