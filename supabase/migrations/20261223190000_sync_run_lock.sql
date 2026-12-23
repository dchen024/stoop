-- Incident 2026-12-23: the 16:15 UTC sync read everything, but finish_ingest_run() failed
-- with "canceling statement due to statement timeout", so the run was later marked
-- "abandoned" although nothing was wrong with it.
--
-- Cause: apply_hpd_rows() updated the run's row in ingest_runs for each 500-row batch, and
-- drain_hpd_queue() applies many batches in one transaction. The first batch locked the row
-- until the drain committed, 40-55 s later on a normal day (~40k rows), and
-- finish_ingest_run() goes through PostgREST, which gives up after 8 s.
--
-- Fix:
--   1. apply_hpd_rows() returns its counts; record_hpd_counts() adds them to ingest_runs.
--      The drain calls it once, at the end.
--   2. enqueue_hpd_page() recognizes a page it already saved, so the edge function can
--      retry it when Supabase's gateway drops the reply (520/525, same day) without
--      queueing the page twice.

create or replace function public.record_hpd_counts(p_counts jsonb[])
returns void
language sql security definer set search_path = '' as $$
  update public.ingest_runs r
     set rows_fetched         = r.rows_fetched  + d.fetched,
         rows_upserted        = r.rows_upserted + d.upserted,
         rows_rejected        = r.rows_rejected + d.rejected,
         newest_source_update = greatest(r.newest_source_update, d.newest_source_update),
         newest_received_at   = greatest(r.newest_received_at, d.newest_received_at)
    from (
      select (c ->> 'run_id')::bigint                        as run_id,
             sum((c ->> 'fetched')::integer)                 as fetched,
             sum((c ->> 'upserted')::integer)                as upserted,
             sum((c ->> 'rejected')::integer)                as rejected,
             max((c ->> 'newest_source_update')::timestamptz) as newest_source_update,
             max((c ->> 'newest_received_at')::timestamptz)   as newest_received_at
      from unnest(p_counts) as c
      group by 1
    ) d
   where r.id = d.run_id;
$$;
revoke execute on function public.record_hpd_counts(jsonb[]) from public, anon, authenticated;
grant  execute on function public.record_hpd_counts(jsonb[]) to service_role;

-- Same body as 20261111001500, except that the ingest_runs update at the end is gone.
CREATE OR REPLACE FUNCTION public.apply_hpd_rows(p_run_id bigint, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_fetched  integer;
  v_rejected integer;
  v_upserted integer;
  v_changed  bigint[];
  v_newest_update   timestamptz;
  v_newest_received timestamptz;
begin
  if jsonb_array_length(p_rows) = 0 then
    return jsonb_build_object('fetched', 0, 'upserted', 0, 'rejected', 0);
  end if;

  create temp table _src on commit drop as
  select r.*, (r.problem_id ~ '^[0-9]+$' and r.complaint_id ~ '^[0-9]+$' and r.building_id ~ '^[0-9]+$'
               and upper(trim(r.borough)) in ('MANHATTAN','BRONX','BROOKLYN','QUEENS','STATEN ISLAND')
               and nullif(trim(r.house_number), '') is not null
               and nullif(trim(r.street_name), '') is not null
               and nullif(trim(r.major_category), '') is not null
               and r.received_date is not null
               and r.":updated_at" is not null
               and upper(r.complaint_status) in ('OPEN','CLOSE')
               and upper(r.problem_status) in ('OPEN','CLOSE')) as ok
  from jsonb_to_recordset(p_rows) as r(
    problem_id text, complaint_id text, building_id text, borough text,
    house_number text, street_name text, post_code text, bbl text, bin text,
    block text, lot text,
    apartment text, unit_type text, space_type text, type text,
    major_category text, minor_category text, problem_code text,
    complaint_status text, complaint_status_date text,
    problem_status text, problem_status_date text, status_description text,
    problem_duplicate_flag text, received_date text,
    latitude text, longitude text, nta text, community_board text, council_district text,
    ":updated_at" text
  );

  select count(*), count(*) filter (where not ok) into v_fetched, v_rejected from pg_temp._src;

  insert into public.ingest_rejects (run_id, source_key, reason, payload)
  select p_run_id, s.problem_id,
         case
           when s.building_id is null or s.building_id !~ '^[0-9]+$' then 'missing building_id'
           when s.problem_id  is null or s.problem_id  !~ '^[0-9]+$' then 'missing problem_id'
           when nullif(trim(s.house_number), '') is null or nullif(trim(s.street_name), '') is null then 'missing address'
           else 'invalid field'
         end,
         to_jsonb(s) - 'ok'
  from pg_temp._src s where not s.ok;

  -- Values dropped from rows that were otherwise kept, for audit (see dropped_values).
  insert into public.dropped_values as d (table_name, row_id, column_name, dropped_value, reason, source)
  select 'buildings', v.building_id, v.column_name, v.dropped_value, min(v.reason), 'hpd feed'
  from (
    select s.building_id::bigint as building_id, x.column_name, x.dropped_value, x.reason
    from pg_temp._src s
    cross join lateral (values
      ('bbl', nullif(trim(s.bbl), ''),
       case when nullif(trim(s.bbl), '') is not null and s.bbl !~ '^[1-5][0-9]{9}$' then 'not a 10-digit BBL' end),
      ('bin', nullif(trim(s.bin), ''),
       case when nullif(trim(s.bin), '') is not null and public.real_bin(s.bin) is null then
         case when trim(s.bin) ~ '^[1-5]000000$' then 'NYC placeholder BIN (none assigned)' else 'not a valid BIN' end end),
      ('postcode', nullif(trim(s.post_code), ''),
       case when nullif(trim(s.post_code), '') is not null and s.post_code !~ '^[0-9]{5}$' then 'not a 5-digit zip code' end),
      ('community_board', nullif(trim(s.community_board), ''),
       case when nullif(trim(s.community_board), '') is not null
             and not (s.community_board ~ '^[0-9]{1,2}$' and s.community_board::int between 1 and 99)
            then 'not a community board number' end),
      ('council_district', nullif(trim(s.council_district), ''),
       case when nullif(trim(s.council_district), '') is not null
             and not (s.council_district ~ '^[0-9]{1,2}$' and s.council_district::int between 1 and 51)
            then 'not a council district (1-51)' end),
      ('latitude,longitude', nullif(trim(coalesce(s.latitude, '') || ',' || coalesce(s.longitude, '')), ','),
       case when (nullif(trim(s.latitude), '') is not null or nullif(trim(s.longitude), '') is not null)
             and not (s.latitude ~ '^-?[0-9.]+$' and s.longitude ~ '^-?[0-9.]+$'
                      and s.latitude::float8 between 40.40 and 41.00 and s.longitude::float8 between -74.30 and -73.60)
            then 'coordinates outside NYC' end)
    ) as x(column_name, dropped_value, reason)
    where s.ok and x.reason is not null
  ) v
  group by v.building_id, v.column_name, v.dropped_value
  on conflict (table_name, row_id, column_name, dropped_value) do update
    set last_seen = now(), times_seen = d.times_seen + 1;

  -- Lookups first.
  insert into public.categories (name)
  select distinct upper(trim(s.major_category)) from pg_temp._src s where s.ok
  on conflict do nothing;

  insert into public.status_descriptions (description, status, closure_reason)
  select distinct on (trim(s.status_description))
         trim(s.status_description),
         upper(s.problem_status)::public.complaint_status,
         public.classify_closure(s.status_description, upper(s.problem_status)::public.complaint_status)
  from pg_temp._src s
  where s.ok and nullif(trim(s.status_description), '') is not null
  order by trim(s.status_description)
  on conflict (description) do nothing;

  -- Buildings: latest row per building wins for address fields, but identifiers use
  -- any valid value seen for that building in the batch. HPD omits bbl/bin on some
  -- complaint rows (Sodabase flagged ~0.5% of buildings missing them); block + lot
  -- are always present, so BBL is derived from them when the feed leaves it out.
  with ids as (
    select s.building_id::bigint as building_id,
           max(s.bbl) filter (where s.bbl ~ '^[1-5][0-9]{9}$') as bbl,
           max(public.real_bin(s.bin)) as bin,
           max(public.make_bbl(upper(trim(s.borough))::public.borough, s.block, s.lot)) as derived_bbl
    from pg_temp._src s
    where s.ok
    group by s.building_id::bigint
  )
  insert into public.buildings as b (
    building_id, bbl, bin, borough, house_number, street_name, postcode,
    nta, community_board, council_district, latitude, longitude)
  select distinct on (s.building_id::bigint)
    s.building_id::bigint,
    coalesce(ids.bbl, ids.derived_bbl),
    ids.bin,
    upper(trim(s.borough))::public.borough,
    trim(s.house_number),
    trim(s.street_name),
    case when s.post_code ~ '^[0-9]{5}$' then s.post_code end,
    nullif(trim(s.nta), ''),
    case when s.community_board ~ '^[0-9]{1,2}$' and s.community_board::int between 1 and 99 then s.community_board::smallint end,
    case when s.council_district ~ '^[0-9]{1,2}$' and s.council_district::int between 1 and 51 then s.council_district::smallint end,
    case when s.latitude ~ '^-?[0-9.]+$' and s.longitude ~ '^-?[0-9.]+$'
          and s.latitude::float8 between 40.40 and 41.00 and s.longitude::float8 between -74.30 and -73.60
         then s.latitude::float8 end,
    case when s.latitude ~ '^-?[0-9.]+$' and s.longitude ~ '^-?[0-9.]+$'
          and s.latitude::float8 between 40.40 and 41.00 and s.longitude::float8 between -74.30 and -73.60
         then s.longitude::float8 end
  from pg_temp._src s
  join ids on ids.building_id = s.building_id::bigint
  where s.ok
  order by s.building_id::bigint, s.":updated_at" desc
  on conflict (building_id) do update set
    bbl              = coalesce(b.bbl, excluded.bbl),
    bin              = coalesce(b.bin, excluded.bin),
    borough          = excluded.borough,
    house_number     = excluded.house_number,
    street_name      = excluded.street_name,
    postcode         = coalesce(excluded.postcode, b.postcode),
    nta              = coalesce(excluded.nta, b.nta),
    community_board  = coalesce(excluded.community_board, b.community_board),
    council_district = coalesce(excluded.council_district, b.council_district),
    latitude         = coalesce(excluded.latitude, b.latitude),
    longitude        = coalesce(excluded.longitude, b.longitude)
  -- Same expressions as the SET list: only rewrite the row if one of them changes it.
  where (b.bbl, b.bin, b.borough, b.house_number, b.street_name, b.postcode,
         b.nta, b.community_board, b.council_district, b.latitude, b.longitude)
        is distinct from
        (coalesce(b.bbl, excluded.bbl), coalesce(b.bin, excluded.bin), excluded.borough,
         excluded.house_number, excluded.street_name, coalesce(excluded.postcode, b.postcode),
         coalesce(excluded.nta, b.nta), coalesce(excluded.community_board, b.community_board),
         coalesce(excluded.council_district, b.council_district),
         coalesce(excluded.latitude, b.latitude), coalesce(excluded.longitude, b.longitude));

  -- Complaints: never let an older city update overwrite a newer one.
  with up as (
    insert into public.complaints as c (
      problem_id, complaint_id, building_id, apartment, unit_type, space_type, urgency,
      category, subcategory, problem_code, complaint_status, problem_status,
      status_description_id, is_duplicate, received_at, status_changed_at, source_updated_at)
    select distinct on (s.problem_id::bigint)
      s.problem_id::bigint,
      s.complaint_id::bigint,
      s.building_id::bigint,
      nullif(trim(s.apartment), ''),
      nullif(trim(s.unit_type), ''),
      nullif(trim(s.space_type), ''),
      coalesce(nullif(upper(trim(s.type)), ''), 'UNKNOWN'),
      upper(trim(s.major_category)),
      nullif(upper(trim(s.minor_category)), ''),
      nullif(upper(trim(s.problem_code)), ''),
      upper(s.complaint_status)::public.complaint_status,
      upper(s.problem_status)::public.complaint_status,
      sd.id,
      coalesce(upper(s.problem_duplicate_flag) = 'Y', false),
      s.received_date::timestamp at time zone 'America/New_York',
      s.problem_status_date::timestamp at time zone 'America/New_York',
      s.":updated_at"::timestamptz
    from pg_temp._src s
    left join public.status_descriptions sd on sd.description = trim(s.status_description)
    where s.ok
    order by s.problem_id::bigint, s.":updated_at" desc
    on conflict (problem_id) do update set
      complaint_status      = excluded.complaint_status,
      problem_status        = excluded.problem_status,
      status_description_id = excluded.status_description_id,
      status_changed_at     = excluded.status_changed_at,
      is_duplicate          = excluded.is_duplicate,
      source_updated_at     = excluded.source_updated_at,
      ingested_at           = now()
    where c.source_updated_at < excluded.source_updated_at
    returning c.building_id
  )
  select count(*), coalesce(array_agg(distinct up.building_id), '{}') into v_upserted, v_changed from up;

  -- Stats depend only on complaints, so only buildings with a written complaint need a refresh.
  insert into public.building_stats as bs (
    building_id, season, complaints_total, complaints_open, heat_complaints,
    complaint_days, heat_days, no_access_closures, last_complaint_at, refreshed_at)
  select c.building_id, c.season,
         count(*),
         count(*) filter (where c.problem_status = 'OPEN'),
         count(*) filter (where c.category = 'HEAT/HOT WATER'),
         count(distinct (c.received_at at time zone 'America/New_York')::date),
         count(distinct (c.received_at at time zone 'America/New_York')::date) filter (where c.category = 'HEAT/HOT WATER'),
         count(*) filter (where sd.closure_reason = 'no_access'),
         max(c.received_at),
         now()
  from public.complaints c
  left join public.status_descriptions sd on sd.id = c.status_description_id
  where c.building_id = any(v_changed)
  group by c.building_id, c.season
  on conflict (building_id, season) do update set
    complaints_total   = excluded.complaints_total,
    complaints_open    = excluded.complaints_open,
    heat_complaints    = excluded.heat_complaints,
    complaint_days     = excluded.complaint_days,
    heat_days          = excluded.heat_days,
    no_access_closures = excluded.no_access_closures,
    last_complaint_at  = excluded.last_complaint_at,
    refreshed_at       = excluded.refreshed_at;

  -- The run's totals are the caller's job (record_hpd_counts): updating ingest_runs here
  -- would lock that row until the whole drain commits.
  select max(s.":updated_at"::timestamptz),
         max(s.received_date::timestamp at time zone 'America/New_York')
    into v_newest_update, v_newest_received
  from pg_temp._src s where s.ok;

  drop table pg_temp._src;

  return jsonb_build_object(
    'fetched', v_fetched, 'upserted', v_upserted, 'rejected', v_rejected,
    'newest_source_update', v_newest_update, 'newest_received_at', v_newest_received);
end $function$;

create or replace function public.ingest_hpd_batch(p_run_id bigint, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  if jsonb_array_length(p_rows) = 0 then
    return jsonb_build_object('fetched', 0, 'upserted', 0, 'rejected', 0);
  end if;
  v_result := public.apply_hpd_rows(p_run_id, p_rows);
  perform public.record_hpd_counts(array[v_result || jsonb_build_object('run_id', p_run_id)]);
  perform public.save_hpd_position(p_rows);
  return v_result;
end $$;

create or replace function public.drain_hpd_queue(
  p_budget       interval default '40 seconds',
  p_max_attempts integer  default 5,
  p_vt_seconds   integer  default 300)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_started timestamptz := clock_timestamp();
  v_msg     record;
  v_run_id  bigint;
  v_result  jsonb;
  v_applied integer := 0;
  v_failed  integer := 0;
  v_dead    integer := 0;
  v_err     text;
  v_counts  jsonb[] := '{}';
begin
  if not pg_try_advisory_xact_lock(hashtext('public.drain_hpd_queue')) then
    return jsonb_build_object('skipped', 'another drain is running');
  end if;

  while clock_timestamp() - v_started < p_budget loop
    select * into v_msg from pgmq.read('hpd_ingest', p_vt_seconds, 1);
    exit when not found;

    v_run_id := (v_msg.message ->> 'run_id')::bigint;

    if v_msg.read_ct > p_max_attempts then
      perform pgmq.archive('hpd_ingest', v_msg.msg_id);
      insert into public.ingest_queue_failures (msg_id, run_id, attempt, error, dead)
      values (v_msg.msg_id,
              (select r.id from public.ingest_runs r where r.id = v_run_id),
              v_msg.read_ct,
              format('gave up after %s tries; rows kept in pgmq.a_hpd_ingest', p_max_attempts),
              true);
      v_dead := v_dead + 1;
      continue;
    end if;

    begin
      v_result := public.apply_hpd_rows(v_run_id, v_msg.message -> 'rows');
      perform pgmq.delete('hpd_ingest', v_msg.msg_id);
      v_counts := v_counts || (v_result || jsonb_build_object('run_id', v_run_id));
      v_applied := v_applied + 1;
    exception when others then
      get stacked diagnostics v_err = message_text;
      insert into public.ingest_queue_failures (msg_id, run_id, attempt, error)
      values (v_msg.msg_id,
              (select r.id from public.ingest_runs r where r.id = v_run_id),
              v_msg.read_ct,
              left(v_err, 500));
      v_failed := v_failed + 1;
      -- The message stays invisible for p_vt_seconds, then is retried.
    end;
  end loop;

  -- Last, so the runs' rows are locked only for the commit, not for the whole drain.
  perform public.record_hpd_counts(v_counts);

  return jsonb_build_object('applied', v_applied, 'failed', v_failed, 'dead', v_dead);
end $$;

create or replace function public.enqueue_hpd_page(p_run_id bigint, p_rows jsonb, p_chunk integer default 500)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_n    integer := jsonb_array_length(p_rows);
  v_msgs jsonb[];
  v_last jsonb   := p_rows -> -1;
  v_saved boolean;
begin
  if v_n = 0 then
    return jsonb_build_object('fetched', 0, 'queued_batches', 0);
  end if;
  if p_chunk < 1 then
    raise exception 'p_chunk must be positive';
  end if;

  -- The position is saved with the page, so if it already points at this page's last row,
  -- an earlier try went in and only its reply was lost. The row lock makes a retry wait
  -- for a try that is still running.
  select k.updated_at = (v_last ->> ':updated_at')::timestamptz and k.row_id = v_last ->> ':id'
    into v_saved
    from public.ingest_cursors k where k.source = 'hpd_complaints' for update;
  if v_saved then
    return jsonb_build_object('fetched', v_n, 'queued_batches', 0, 'already_saved', true);
  end if;

  select array_agg(jsonb_build_object('run_id', p_run_id, 'rows', chunk) order by i)
    into v_msgs
  from (
    select i, jsonb_agg(p_rows -> j order by j) as chunk
    from generate_series(0, v_n - 1) as j,
         lateral (select j / p_chunk as i) g
    group by i
  ) c;

  perform pgmq.send_batch('hpd_ingest', v_msgs);
  perform public.save_hpd_position(p_rows);

  return jsonb_build_object('fetched', v_n, 'queued_batches', cardinality(v_msgs));
end $$;
