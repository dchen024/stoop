-- Precomputed totals for the homepage.
--
-- category_summary(), top_buildings() and map_buildings() each aggregated every complaint
-- of the season on every page load. By late December that was ~270k rows and 1.5 s per
-- query on an idle database, and the homepage runs them together under anon's 3 s
-- statement timeout, so they were cancelled on almost every load (and the page showed 0).
-- They now read one row per building and category, rebuilt every 15 minutes.

-- Not an API schema: PostgREST only serves public, so this is reachable only through the
-- functions below. They stay security invoker, hence the grants.
create schema if not exists internal;
grant usage on schema internal to anon, authenticated, service_role;

-- category '*' is the building's total. It can't be summed from the other rows because
-- complaint_days counts distinct days. Duplicate HPD ids count as one building.
create materialized view internal.building_category_totals as
select c.season,
       coalesce(c.category, '*')                           as category,
       coalesce(a.canonical_id, c.building_id)             as building_id,
       count(*)                                            as complaints,
       count(*) filter (where c.problem_status = 'OPEN')   as open_complaints,
       count(distinct (c.received_at at time zone 'America/New_York')::date) as complaint_days
from public.complaints c
left join public.building_aliases a on a.alias_id = c.building_id
where c.season >= public.current_season() - 1
group by grouping sets (
  (c.season, coalesce(a.canonical_id, c.building_id), c.category),
  (c.season, coalesce(a.canonical_id, c.building_id))
);

-- Unique index: required by "refresh ... concurrently", and serves every lookup below.
create unique index building_category_totals_key
  on internal.building_category_totals (season, category, building_id);
analyze internal.building_category_totals;

grant select on internal.building_category_totals to anon, authenticated, service_role;

create or replace function public.category_summary(p_season smallint default public.current_season())
returns table (category text, complaints bigint, open_complaints bigint, buildings bigint)
language sql stable
set search_path = ''
as $$
  select t.category, sum(t.complaints)::bigint, sum(t.open_complaints)::bigint, count(*)
  from internal.building_category_totals t
  where t.season = p_season and t.category <> '*'
  group by t.category
  order by 2 desc
$$;

create or replace function public.top_buildings(
  p_category text default null,
  p_limit integer default 10,
  p_sort text default 'complaints',
  p_season smallint default public.current_season())
returns table (building_id bigint, address text, borough public.borough, nta text,
               complaints bigint, open_complaints bigint, complaint_days bigint)
language sql stable
set search_path = ''
as $$
  select b.building_id, b.address, b.borough, b.nta, t.complaints, t.open_complaints, t.complaint_days
  from internal.building_category_totals t
  join public.buildings b on b.building_id = t.building_id
  where t.season = p_season and t.category = coalesce(p_category, '*')
  order by
    case p_sort when 'open' then t.open_complaints when 'days' then t.complaint_days else t.complaints end desc,
    t.complaints desc,
    t.complaint_days desc,
    b.building_id
  limit least(greatest(p_limit, 1), 50)
$$;

create or replace function public.map_buildings(
  p_category text default null,
  p_open_only boolean default true,
  p_limit integer default 3000,
  p_season smallint default public.current_season())
returns table (building_id bigint, address text, latitude double precision, longitude double precision,
               complaints bigint, open_complaints bigint)
language sql stable
set search_path = ''
as $$
  select b.building_id, b.address, b.latitude, b.longitude, t.complaints, t.open_complaints
  from internal.building_category_totals t
  join public.buildings b on b.building_id = t.building_id
  where t.season = p_season and t.category = coalesce(p_category, '*')
    and b.latitude is not null
    and (not p_open_only or t.open_complaints > 0)
  order by t.complaints desc, b.building_id
  limit least(greatest(p_limit, 1), 5000)
$$;

-- HPD publishes once a day, so most syncs write nothing. Rebuild only when a complaint was
-- written (apply_hpd_rows stamps building_stats.refreshed_at for exactly those buildings) or
-- a duplicate id was found, and once a day regardless. "concurrently" keeps the old totals
-- readable meanwhile and writes only the rows that changed.
create table internal.homepage_totals_refresh (
  only_row   boolean primary key default true check (only_row),
  started_at timestamptz not null
);
insert into internal.homepage_totals_refresh (started_at) values (now());

create function internal.refresh_homepage_totals()
returns boolean
language plpgsql set search_path = '' as $$
declare
  v_last timestamptz;
begin
  select r.started_at into v_last from internal.homepage_totals_refresh r for update;

  -- refreshed_at is when the writing transaction began, so it can be older than a refresh
  -- that didn't see it yet. drain_hpd_queue() is capped at 55 s; look back 5 minutes.
  if v_last > now() - interval '1 day'
     and not exists (select 1 from public.building_stats s where s.refreshed_at > v_last - interval '5 minutes')
     and not exists (select 1 from public.building_aliases a where a.created_at > v_last - interval '5 minutes')
  then
    return false;
  end if;

  refresh materialized view concurrently internal.building_category_totals;
  update internal.homepage_totals_refresh set started_at = now();
  return true;
end $$;

revoke execute on function internal.refresh_homepage_totals() from public;

-- Five minutes after each sync starts, once drain-hpd-queue has applied most of it.
select cron.schedule(
  'refresh-homepage-totals',
  '5-59/15 * * * *',
  $$ set statement_timeout = '120s'; select internal.refresh_homepage_totals(); $$
);
