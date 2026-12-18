-- body_trend averaged raw weights before choosing a unit, so a week that mixed
-- lb and kg entries came out as a meaningless number. Every entry is converted
-- to kg first; 0.45359237 is the definition of a pound, not a coaching number.
create or replace view body_trend with (security_invoker = true) as
with weekly as (
  select
    user_id,
    date_trunc('week', date)::date as week_start,
    avg(case when unit = 'lb' then weight * 0.45359237 else weight end) as avg_weight,
    count(*) as entries
  from body_metrics
  where weight is not null and unit is not null
  group by user_id, date_trunc('week', date)
)
select
  w.user_id,
  w.week_start,
  round(w.avg_weight, 2) as avg_weight,
  'kg'::text as unit,
  w.entries,
  round((w.avg_weight - p.avg_weight) / 3, 3) as rate_3w
from weekly w
left join weekly p on p.user_id = w.user_id and p.week_start = w.week_start - 21;
