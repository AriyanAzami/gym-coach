-- Two more columns on lift_state, appended so existing readers are unaffected.
--   floor_miss_count — consecutive latest exposures at the latest weight in which
--     some counted set fell below rep_min of the slot for that exercise in the
--     block that was current on the exposure's date, and its lowest set did not
--     beat the previous exposure's lowest set. Catches a lift that wobbles under
--     its floor without ever repeating the same rep pattern, without flagging a
--     lift whose weakest set is still climbing.
--   last_weight_delta — the latest exposure's weight minus the one before it;
--     negative means the load went down. Null on a first exposure.
create or replace view lift_state with (security_invoker = true) as
with base as (
  select
    e.user_id,
    e.exercise_id,
    e.session_id,
    e.date,
    e.weight,
    e.full_reps,
    (select min(r) from unnest(e.full_reps) r) as min_reps,
    f.rep_min
  from lift_exposures e
  left join lateral (
    select bs.rep_min
    from block_slots bs
    join block_days d on d.id = bs.day_id
    join blocks b on b.id = d.block_id
    where bs.user_id = e.user_id
      and bs.exercise_id = e.exercise_id
      and b.status in ('active', 'archived')
      and b.starts_on <= e.date
    order by b.starts_on desc, b.created_at desc
    limit 1
  ) f on true
),
ordered as (
  select
    user_id,
    exercise_id,
    session_id,
    date,
    weight,
    full_reps,
    lag(weight) over w as prev_weight,
    lag(full_reps) over w as prev_full_reps,
    row_number() over (
      partition by user_id, exercise_id order by date desc, session_id desc
    ) as rn_desc,
    coalesce(min_reps < rep_min, false)
      and not coalesce(min_reps > lag(min_reps) over w, false) as below_floor
  from base
  window w as (partition by user_id, exercise_id order by date, session_id)
),
marked as (
  select
    user_id,
    exercise_id,
    rn_desc,
    below_floor,
    (prev_weight is not null and weight = prev_weight) as same_weight,
    (prev_weight is not null and weight = prev_weight and full_reps = prev_full_reps) as same_both,
    weight - prev_weight as weight_delta
  from ordered
),
changes as (
  select
    user_id,
    exercise_id,
    coalesce(min(rn_desc) filter (where not same_weight), count(*) + 1) as first_change_rn
  from marked
  group by user_id, exercise_id
),
runs as (
  select
    m.user_id,
    m.exercise_id,
    c.first_change_rn - 1 as sessions_since_change,
    coalesce(min(m.rn_desc) filter (where not m.same_both), count(*) + 1) - 1 as stall_count,
    coalesce(min(m.rn_desc) filter (
      where not m.below_floor or m.rn_desc > c.first_change_rn
    ), count(*) + 1) - 1 as floor_miss_count,
    max(m.weight_delta) filter (where m.rn_desc = 1) as last_weight_delta
  from marked m
  join changes c on c.user_id = m.user_id and c.exercise_id = m.exercise_id
  group by m.user_id, m.exercise_id, c.first_change_rn
),
latest as (
  select distinct on (user_id, exercise_id)
    user_id, exercise_id, date, weight, unit, reps, full_reps, work_sets
  from lift_exposures
  order by user_id, exercise_id, date desc, session_id desc
)
select
  x.user_id,
  x.id as exercise_id,
  x.name,
  x.primary_muscle,
  x.equipment,
  x.load_mode,
  x.flag,
  x.active,
  l.date as last_date,
  l.weight as last_weight,
  l.unit as last_unit,
  l.reps as last_reps,
  l.full_reps as last_full_reps,
  l.work_sets as last_sets,
  coalesce(r.sessions_since_change, 0) as sessions_since_change,
  coalesce(r.stall_count, 0) as stall_count,
  coalesce(r.floor_miss_count, 0) as floor_miss_count,
  r.last_weight_delta
from exercises x
left join latest l on l.exercise_id = x.id
left join runs r on r.exercise_id = x.id;
