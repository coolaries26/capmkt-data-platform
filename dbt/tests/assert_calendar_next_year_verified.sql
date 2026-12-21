{{ config(severity='warn') }}
-- Reminder, not an error: any day in the next 45 days that rests on the weekday rule alone, because the exchange's
-- holiday list for that year is not in config/nse_holidays.csv yet. NSE usually publishes next year's list in
-- mid-December. Add the dates to the CSV, then run `load-calendar`.
select min(cal_date) as first_unverified_day, count(*) as days
from {{ source('ref', 'trading_calendar') }}
where source = 'weekday_rule_unverified'
  and cal_date between current_date and current_date + 45
having count(*) > 0
