-- Apply once after 011_today.sql
begin;

alter table public.todo_tasks add column today_decisions jsonb not null default '{}' check(jsonb_typeof(today_decisions)='object');
alter table public.today_items
  add column lineage uuid,
  add column manual boolean not null default true,
  add column carry_enabled boolean not null default false,
  add column legacy_completed_at timestamptz,
  add column decision jsonb,
  add column field_versions jsonb not null default '{}' check(jsonb_typeof(field_versions)='object'),
  add constraint today_lineage_shape check(lineage is null or (todo_task_id is null and lineage<>id)),
  add constraint today_decision_shape check(decision is null or (todo_task_id is null and jsonb_typeof(decision)='array')),
  add constraint today_legacy_shape check(legacy_completed_at is null or todo_task_id is not null),
  add constraint today_id_owner unique(id,user_id),
  add constraint today_lineage_owner foreign key(lineage,user_id) references public.today_items(id,user_id);
create unique index today_logical_date on public.today_items(user_id,coalesce(todo_task_id,lineage,id),plan_date);

alter table public.today_items disable trigger touch_updated;
update public.today_items i set legacy_completed_at=t.completed_at
  from public.todo_tasks t where i.user_id=t.user_id and i.todo_task_id=t.id and t.completed_at is not null;
alter table public.today_items enable trigger touch_updated;

create function public.trackstudy_today_lineage() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if tg_op='UPDATE' and new.lineage is distinct from old.lineage then
    raise exception 'Today lineage is immutable';
  end if;
  if new.lineage is not null and not exists(
    select 1 from public.today_items where user_id=new.user_id and id=new.lineage
      and lineage is null and todo_task_id is null and plan_date<new.plan_date
  ) then
    raise exception 'Invalid Today lineage';
  end if;
  return new;
end;
$$;
create trigger today_lineage before insert or update on public.today_items
  for each row execute function public.trackstudy_today_lineage();

create function public.trackstudy_today_newer(a jsonb,b jsonb) returns boolean
language sql immutable set search_path='' as $$
  select (coalesce((a->>0)::bigint,0),coalesce(a->>1,'') collate "C") >
         (coalesce((b->>0)::bigint,0),coalesce(b->>1,'') collate "C")
$$;

create function public.trackstudy_today_valid_decision(d jsonb, plan date) returns boolean
language plpgsql immutable set search_path='' as $$
begin
  if jsonb_typeof(d) is distinct from 'array' or jsonb_array_length(d)<>5 then return false; end if;
  return coalesce(
    jsonb_typeof(d->0)='number' and d->>0 ~ '^[0-9]+$'
    and (d->>0)::bigint between 1 and 9007199254740991
    and jsonb_typeof(d->1)='string' and length(d->>1) between 1 and 64
    and jsonb_typeof(d->2)='string' and d->>2 ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    and (d->>2)::date between plan and date '9999-12-31'
    and jsonb_typeof(d->3)='string' and isfinite((d->>3)::timestamptz)
    and jsonb_typeof(d->4) in ('boolean','null'),false);
end;
$$;

create function public.trackstudy_today_merge_fields(a jsonb,b jsonb,a_wins boolean) returns jsonb
language plpgsql immutable set search_path='' as $$
declare
  fields jsonb := '{}'::jsonb;
  res jsonb := case when a_wins then a else b end;
  group_name text; cols text[]; col text;
  av jsonb; bv jsonb; removed jsonb; active jsonb;
  ma jsonb := a->'field_versions'->'membership';
  mb jsonb := b->'field_versions'->'membership';
  ar boolean := a->>'removed_at' is not null;
  br boolean := b->>'removed_at' is not null;
  am boolean := (a->>'manual')::boolean;
  bm boolean := (b->>'manual')::boolean;
  take_a boolean; selected jsonb; active_epoch boolean;
begin
  if ar<>br then
    removed := case when ar then ma else mb end;
    active := case when ar then mb else ma end;
    if a->>'todo_task_id' is not null and jsonb_array_length(active)=3
       and coalesce((active->2->>coalesce(removed->>1,''))::bigint,0) >= coalesce((removed->>0)::bigint,0) then
      active_epoch := not ar;
    end if;
  elsif not ar and ma is distinct from mb and
    (jsonb_array_length(ma)=3 or jsonb_array_length(mb)=3) then
    active_epoch := public.trackstudy_today_newer(ma,mb);
  end if;
  for group_name in select unnest(array['position','interval','colour','text','membership','legacy']) loop
    cols := case group_name
      when 'interval' then array['start_minute','end_minute']
      when 'membership' then array['removed_at']
      when 'legacy' then array['completed_at','legacy_completed_at']
      else array[group_name] end;
    av := a->'field_versions'->group_name;
    bv := b->'field_versions'->group_name;
    if active_epoch is not null and group_name<>'legacy' then
      take_a := active_epoch;
    elsif group_name='membership' and ar<>br then
      take_a := ar;
    elsif public.trackstudy_today_newer(av,bv) then
      take_a := true;
    elsif public.trackstudy_today_newer(bv,av) then
      take_a := false;
    else
      take_a := case when am<>bm then am else a_wins end;
    end if;
    selected := case when take_a then a else b end;
    if selected->'field_versions' ? group_name then
      fields := fields || jsonb_build_object(group_name,selected->'field_versions'->group_name);
    end if;
    foreach col in array cols loop
      res := res || jsonb_build_object(col,selected->col);
    end loop;
  end loop;
  return res || jsonb_build_object(
    'field_versions',fields,'manual',am or bm,
    'carry_enabled',(a->>'carry_enabled')::boolean or (b->>'carry_enabled')::boolean,
    'decision',case when public.trackstudy_today_newer(b->'decision',a->'decision')
                   then b->'decision' else a->'decision' end);
end;
$$;

-- Keep the existing RPC for unrelated data and block old clients from writing
-- the two tables whose completion semantics changed
create schema if not exists trackstudy_internal;
revoke all on schema trackstudy_internal from public,anon;
grant usage on schema trackstudy_internal to authenticated;
alter function public.trackstudy_merge(text,jsonb) rename to trackstudy_merge_011;
alter function public.trackstudy_merge_011(text,jsonb) set schema trackstudy_internal;

create function public.trackstudy_merge(p_table text,p_row jsonb) returns jsonb
language plpgsql security invoker set search_path='' as $$
begin
  if p_table in ('today_items','todo_tasks') then
    raise exception 'Update TrackStudy to 1.13 or later to synchronize Today and To-Do List';
  end if;
  return trackstudy_internal.trackstudy_merge_011(p_table,p_row);
end;
$$;

create function public.trackstudy_merge_v13(p_table text,p_row jsonb) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare
  owner_id uuid := auth.uid();
  incoming jsonb; existing jsonb; merged jsonb; result jsonb;
  canonical uuid; assignments text; winner boolean;
  ih jsonb; eh jsonb; joined jsonb; decision_log jsonb; latest jsonb;
  entry record; field jsonb;
begin
  if owner_id is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_table is null or p_table not in ('today_items','todo_tasks') then
    return public.trackstudy_merge(p_table,p_row);
  end if;
  if jsonb_typeof(p_row) is distinct from 'object' or p_row->>'id' is null
     or coalesce((p_row->>'sync_version')::bigint,0) not between 1 and 9007199254740991
     or coalesce(length(p_row->>'sync_writer'),0) not between 1 and 64 then
    raise exception 'Invalid sync version';
  end if;
  ih := public.trackstudy_history(p_row);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(owner_id::text,0));
  canonical := (p_row->>'id')::uuid;
  if p_table='today_items' then
    if not (p_row ?& array['plan_date','todo_task_id','lineage','text','position','start_minute','end_minute',
       'colour','completed_at','removed_at','created_at','updated_at',
       'manual','carry_enabled','legacy_completed_at','decision','field_versions'])
       or p_row->>'plan_date' is null or p_row->>'plan_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
       or jsonb_typeof(p_row->'position') is distinct from 'number' or p_row->>'position' !~ '^[0-9]+$'
       or jsonb_typeof(p_row->'manual') is distinct from 'boolean'
       or jsonb_typeof(p_row->'carry_enabled') is distinct from 'boolean'
       or jsonb_typeof(p_row->'field_versions') is distinct from 'object'
       or (p_row->>'text' is not null and jsonb_typeof(p_row->'text') is distinct from 'string')
       or (p_row->>'start_minute' is not null and (jsonb_typeof(p_row->'start_minute') is distinct from 'number'
            or p_row->>'start_minute' !~ '^[0-9]+$'))
       or (p_row->>'end_minute' is not null and (jsonb_typeof(p_row->'end_minute') is distinct from 'number'
            or p_row->>'end_minute' !~ '^[0-9]+$')) then
      raise exception 'Invalid Today record';
    end if;
    if p_row->>'decision' is not null and not public.trackstudy_today_valid_decision(p_row->'decision',(p_row->>'plan_date')::date) then
      raise exception 'Invalid Today decision';
    end if;
    for entry in select * from jsonb_each(p_row->'field_versions') loop
      field := entry.value;
      if entry.key not in ('position','interval','colour','text','membership','legacy')
         or jsonb_typeof(field) is distinct from 'array' then raise exception 'Invalid Today field version'; end if;
      if jsonb_array_length(field) not between 2 and 3
         or jsonb_typeof(field->0) is distinct from 'number'
         or field->>0 !~ '^[0-9]+$'
         or (field->>0)::bigint not between 1 and 9007199254740991
         or jsonb_typeof(field->1) is distinct from 'string'
         or length(field->>1) not between 1 and 64
         or (jsonb_array_length(field)=3 and
             (entry.key<>'membership' or jsonb_typeof(field->2) is distinct from 'object')) then
        raise exception 'Invalid Today field version';
      end if;
    end loop;
    if p_row->>'todo_task_id' is not null then
      select id into canonical from public.today_items where user_id=owner_id
        and plan_date=(p_row->>'plan_date')::date and todo_task_id=(p_row->>'todo_task_id')::uuid;
      canonical := coalesce(canonical,(p_row->>'id')::uuid);
    end if;
  else
    if jsonb_typeof(p_row->'today_decisions') is distinct from 'object' then raise exception 'Invalid To-Do completion log'; end if;
    for entry in select * from jsonb_each(p_row->'today_decisions') loop
      if entry.key !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or
         entry.key::date not between date '1900-01-01' and date '9999-12-31' or
         not public.trackstudy_today_valid_decision(entry.value,entry.key::date) then
        raise exception 'Invalid To-Do completion log';
      end if;
    end loop;
  end if;
  incoming := p_row || jsonb_build_object('id',canonical,'user_id',owner_id,'revision',1,'sync_history',ih);
  execute format('select to_jsonb(r) from jsonb_populate_record(null::public.%I,$1) r',p_table)
    into incoming using incoming;
  execute format('select to_jsonb(t) from public.%I t where id=$1 and user_id=$2',p_table)
    into existing using canonical,owner_id;
  merged := incoming;
  joined := ih;
  if existing is not null then
    eh := public.trackstudy_history(existing);
    joined := public.trackstudy_history_union(ih,eh);
    winner := case
      when public.trackstudy_covers(ih,eh) and not public.trackstudy_covers(eh,ih) then true
      when public.trackstudy_covers(eh,ih) and not public.trackstudy_covers(ih,eh) then false
      else ((incoming->>'sync_version')::bigint,(incoming->>'sync_writer') collate "C") >
           ((existing->>'sync_version')::bigint,(existing->>'sync_writer') collate "C") end;
    if p_table='today_items' then
      if (incoming->>'plan_date',incoming->>'todo_task_id',incoming->>'lineage')
         is distinct from (existing->>'plan_date',existing->>'todo_task_id',existing->>'lineage') then
        raise exception 'Invalid Today identity';
      end if;
      merged := public.trackstudy_today_merge_fields(incoming,existing,winner);
    else
      if (incoming->>'deleted_at' is not null) <> (existing->>'deleted_at' is not null) then
        winner := incoming->>'deleted_at' is not null;
      end if;
      merged := case when winner then incoming else existing end;
      decision_log := existing->'today_decisions';
      for entry in select * from jsonb_each(incoming->'today_decisions') loop
        if public.trackstudy_today_newer(entry.value,decision_log->entry.key) then
          decision_log := decision_log || jsonb_build_object(entry.key,entry.value);
        end if;
      end loop;
      if not public.trackstudy_covers(ih,eh) and not public.trackstudy_covers(eh,ih)
         and public.trackstudy_content(incoming)<>public.trackstudy_content(existing) then
        insert into public.sync_conflicts(user_id,table_name,record_id,version,writer,payload)
        values(owner_id,p_table,canonical,
          ((case when winner then existing else incoming end)->>'sync_version')::bigint,
          (case when winner then existing else incoming end)->>'sync_writer',
          case when winner then existing else incoming end) on conflict do nothing;
      end if;
      merged := merged || jsonb_build_object('today_decisions',decision_log);
    end if;
  end if;
  if p_table='todo_tasks' then
    select value into latest from jsonb_each(merged->'today_decisions')
      where value->>4 is not null order by key collate "C" desc limit 1;
    if latest is not null then
      merged := merged || jsonb_build_object('completed_at',
        case when (latest->>4)::boolean then (latest->>3)::timestamptz else null end);
    end if;
  end if;
  merged := merged || jsonb_build_object('sync_history',joined);
  if existing is null then
    execute format('insert into public.%I select * from jsonb_populate_record(null::public.%I,$1) returning to_jsonb(%I.*)',p_table,p_table,p_table)
      into result using merged;
  elsif (merged - array['updated_at','created_at','revision']) = (existing - array['updated_at','created_at','revision']) then
    return existing;
  else
    select string_agg(format('%I=r.%I',column_name,column_name),',') into assignments from information_schema.columns
      where table_schema='public' and table_name=p_table and column_name not in ('id','user_id','created_at','revision');
    execute format('update public.%I t set %s from jsonb_populate_record(null::public.%I,$1) r where t.id=$2 and t.user_id=$3 returning to_jsonb(t)',p_table,assignments,p_table)
      into result using merged,canonical,owner_id;
  end if;
  return result;
end;
$$;

revoke all on function public.trackstudy_merge(text,jsonb),public.trackstudy_merge_v13(text,jsonb),
 public.trackstudy_today_lineage(),public.trackstudy_today_newer(jsonb,jsonb),
 public.trackstudy_today_valid_decision(jsonb,date),public.trackstudy_today_merge_fields(jsonb,jsonb,boolean)
 from public,anon;
grant execute on function public.trackstudy_merge(text,jsonb),public.trackstudy_merge_v13(text,jsonb),
 public.trackstudy_today_lineage(),public.trackstudy_today_newer(jsonb,jsonb),
 public.trackstudy_today_valid_decision(jsonb,date),public.trackstudy_today_merge_fields(jsonb,jsonb,boolean)
 to authenticated;
notify pgrst, 'reload schema';
commit;
