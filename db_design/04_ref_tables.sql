CREATE TABLE ref.trading_calendar (
    cal_date        date PRIMARY KEY,
    is_trading_day  boolean NOT NULL,
    holiday_desc    text,
    source          text,
    created_at      timestamptz NOT NULL DEFAULT now()
);
-- populate: all dates of the year; weekends false; NSE holidays false with description
create table if not exists monitoring.dq_test_results (
  run_at timestamptz not null default now(), 
  invocation_id text not null, 
  command text, 
  test_name text not null, 
  unique_id text not null, 
  test_type text not null, 
  tested_model text, 
  severity text, 
  status text not null, 
  failures integer, 
  execution_seconds numeric(10,3));
