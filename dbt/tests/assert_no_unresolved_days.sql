{{ config(severity='warn') }}
-- Weekdays that were never ingested (MISSING), failed (FAILED) or are stuck (IN_PROGRESS).
-- Holidays are fine: they show as NO_FILE once an ingest was attempted for that date.
select trade_date, health_status, attempts, failed_attempts
from {{ ref('ingestion_health') }}
where health_status in ('MISSING', 'FAILED', 'IN_PROGRESS')
