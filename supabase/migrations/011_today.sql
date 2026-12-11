-- Apply once after 010_yellow_planning_colour.sql
begin;

create unique index todo_tasks_id_owner on public.todo_tasks(id,user_id);

create table public.today_items (
 id uuid primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 plan_date date not null check(plan_date between date '1900-01-01' and date '9999-12-31'),
 todo_task_id uuid,
 text text,
 position bigint not null check(position>=0),
 start_minute integer,
 end_minute integer,
 colour text not null default 'black' check(colour in ('blue','orange','green','red','black','yellow')),
 completed_at timestamptz,
 removed_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 revision bigint not null default 1,
 sync_version bigint not null default 0 check(sync_version between 0 and 9007199254740991),
 sync_writer text not null default '' check(length(sync_writer)<=64),
 sync_history jsonb not null default '{}'::jsonb check(jsonb_typeof(sync_history)='object'),
 check((todo_task_id is null and text is not null and length(text)>0
        and text=btrim(text,chr(32)||chr(9)||chr(10)||chr(11)||chr(12)||chr(13)))
    or (todo_task_id is not null and text is null and completed_at is null)),
 check((start_minute is null and end_minute is null)
    or (start_minute is not null and end_minute is not null
        and 0<=start_minute and start_minute<end_minute and end_minute<=1440)),
 foreign key(todo_task_id,user_id) references public.todo_tasks(id,user_id),
 unique(user_id,plan_date,todo_task_id)
);

create index today_items_source on public.today_items(todo_task_id,user_id);
create index today_items_sync_cursor on public.today_items(user_id,updated_at,id);

alter table public.today_items enable row level security;
create policy own_select on public.today_items for select to authenticated using ((select auth.uid())=user_id);
create policy own_insert on public.today_items for insert to authenticated with check ((select auth.uid())=user_id);
create policy own_update on public.today_items for update to authenticated using ((select auth.uid())=user_id) with check ((select auth.uid())=user_id);
revoke all on public.today_items from public,anon,authenticated;
grant select,insert,update on public.today_items to authenticated;
create trigger touch_updated before update on public.today_items for each row execute function public.trackstudy_touch();

create function public.trackstudy_today_guard() returns trigger
 language plpgsql security invoker set search_path='' as $$
begin
 if new.id<>old.id or new.plan_date<>old.plan_date or new.todo_task_id is distinct from old.todo_task_id
    or (old.todo_task_id is null and old.removed_at is not null and new.removed_at is null) then
  raise exception 'Invalid Today identity or restoration';
 end if;
 return new;
end;
$$;
revoke all on function public.trackstudy_today_guard() from public,anon;
grant execute on function public.trackstudy_today_guard() to authenticated;
create trigger today_guard before update on public.today_items for each row execute function public.trackstudy_today_guard();

alter table public.sync_conflicts drop constraint sync_conflicts_table_name_check;
alter table public.sync_conflicts add constraint sync_conflicts_table_name_check
 check(table_name in ('categories','weekly_goals','entries','journal','reviews','schedule_blocks','academic_events','todo_topics','todo_tasks','category_states','today_items'));

create or replace function public.trackstudy_merge(p_table text,p_row jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare
  owner_id uuid := auth.uid(); existing jsonb; incoming jsonb; result jsonb;
  canonical uuid; assignments text; winner boolean; incoming_covers boolean; existing_covers boolean;
  ih jsonb; eh jsonb; joined jsonb;
begin
  if owner_id is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_table is null or p_table not in ('categories','weekly_goals','entries','journal','reviews','schedule_blocks','academic_events','todo_topics','todo_tasks','category_states','today_items') then raise exception 'Invalid sync table'; end if;
  if jsonb_typeof(p_row) is distinct from 'object'
     or coalesce((p_row->>'sync_version')::bigint,0) not between 1 and 9007199254740991
     or coalesce(length(p_row->>'sync_writer'),0) not between 1 and 64 then raise exception 'Invalid sync version'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(owner_id::text,0));
  canonical := (p_row->>'id')::uuid;
  if p_table in ('weekly_goals','category_states') then
    execute format('select id from public.%I where user_id=$1 and category_id=$2 and week_start=$3',p_table)
      into canonical using owner_id,(p_row->>'category_id')::uuid,(p_row->>'week_start')::date;
  elsif p_table='reviews' then
    select id into canonical from public.reviews where user_id=owner_id and week_start=(p_row->>'week_start')::date;
  elsif p_table='today_items' then
    if not (p_row ?& array['id','plan_date','todo_task_id','text','position',
      'start_minute','end_minute','colour','completed_at','removed_at','created_at','updated_at'])
      or p_row->>'plan_date' is null or p_row->>'plan_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or (p_row->>'plan_date')::date not between date '1900-01-01' and date '9999-12-31'
      or p_row->>'id' is null or p_row->>'created_at' is null or p_row->>'updated_at' is null
      or jsonb_typeof(p_row->'position')<>'number' or p_row->>'position' !~ '^[0-9]+$'
      or p_row->>'colour' is null or p_row->>'colour' not in ('blue','orange','green','red','black','yellow')
      or ((p_row->>'start_minute' is null) <> (p_row->>'end_minute' is null))
      or (p_row->>'start_minute' is not null and (
          jsonb_typeof(p_row->'start_minute')<>'number' or jsonb_typeof(p_row->'end_minute')<>'number'
          or p_row->>'start_minute' !~ '^[0-9]+$' or p_row->>'end_minute' !~ '^[0-9]+$'
          or (p_row->>'start_minute')::int >= (p_row->>'end_minute')::int
          or (p_row->>'end_minute')::int > 1440)) then
      raise exception 'Invalid Today record';
    end if;
    if p_row->>'todo_task_id' is null then
      if jsonb_typeof(p_row->'text')<>'string' or p_row->>'text'=''
         or p_row->>'text'<>btrim(p_row->>'text',chr(32)||chr(9)||chr(10)||chr(11)||chr(12)||chr(13)) then
        raise exception 'A standalone Today task needs a name';
      end if;
    else
      if p_row->>'text' is not null or p_row->>'completed_at' is not null then
        raise exception 'Linked Today tasks use the original task name and completion';
      end if;
      if not exists(select 1 from public.todo_tasks
        where id=(p_row->>'todo_task_id')::uuid and user_id=owner_id) then
        raise exception 'To-Do task is unavailable' using errcode='23503';
      end if;
      select id into canonical from public.today_items where user_id=owner_id
        and plan_date=(p_row->>'plan_date')::date and todo_task_id=(p_row->>'todo_task_id')::uuid;
    end if;
  end if;
  canonical := coalesce(canonical,(p_row->>'id')::uuid);
  ih := public.trackstudy_history(p_row);
  incoming := p_row || jsonb_build_object('id',canonical,'user_id',owner_id,'revision',1,'sync_history',ih);
  -- Normalize dates/JSON through the actual table type before comparing domain
  -- content; UTC offset spelling and server bookkeeping are not user edits
  execute format('select to_jsonb(r) from jsonb_populate_record(null::public.%I,$1) r',p_table) into incoming using incoming;
  execute format('select to_jsonb(t) from public.%I t where id=$1 and user_id=$2',p_table) into existing using canonical,owner_id;
  -- Older clients omit these optional fields. Preserve them instead of
  -- treating omission as an explicit clear; new clients send null to clear
  if existing is not null then
    if p_table='journal' and not (p_row ? 'answer') then
      incoming := incoming || jsonb_build_object(
        'answer',case when btrim(incoming->>'question')='' then null else existing->'answer' end,
        'answered_at',case when btrim(incoming->>'question')='' then null else existing->'answered_at' end);
    elsif p_table='schedule_blocks' and not (p_row ? 'description') then
      incoming := incoming || jsonb_build_object('description',existing->'description');
    end if;
  end if;
  -- Omission means an older client has no colour preference
  -- Preserve the stored value on updates and default new records to Blue
  if p_table in ('schedule_blocks','academic_events') then
    if not (p_row ? 'colour') then
      incoming := incoming || jsonb_build_object('colour',coalesce(existing->>'colour','blue'));
    elsif p_row->>'colour' is null or p_row->>'colour' not in ('blue','orange','green','red','black','yellow') then
      raise exception 'Invalid planning colour';
    end if;
  end if;
  if existing is null then
    execute format('insert into public.%I select * from jsonb_populate_record(null::public.%I,$1) returning to_jsonb(%I.*)',p_table,p_table,p_table)
      into result using incoming;
    return result;
  end if;
  eh := public.trackstudy_history(existing);
  joined := public.trackstudy_history_union(ih,eh);
  incoming_covers := public.trackstudy_covers(ih,eh);
  existing_covers := public.trackstudy_covers(eh,ih);
  winner := case
    when incoming_covers and not existing_covers then true
    when existing_covers and not incoming_covers then false
    else ((incoming->>'sync_version')::bigint,(incoming->>'sync_writer') collate "C") >
         ((existing->>'sync_version')::bigint,(existing->>'sync_writer') collate "C") end;
  -- Permanent deletion wins even against a later offline edit
  if p_table in ('todo_topics','todo_tasks') and
     (incoming->>'deleted_at' is not null) <> (existing->>'deleted_at' is not null) then
    winner := incoming->>'deleted_at' is not null;
  end if;
  -- A linked membership can be re-added after observing its removal
  if p_table='today_items' then
    if (incoming->>'plan_date',incoming->>'todo_task_id')
       is distinct from (existing->>'plan_date',existing->>'todo_task_id') then
      raise exception 'Invalid Today identity';
    end if;
    if (incoming->>'removed_at' is not null) <> (existing->>'removed_at' is not null) then
      -- Compare the removal stamp because its history may include unrelated edits
      winner := case
        when incoming->>'todo_task_id' is null then incoming->>'removed_at' is not null
        when incoming->>'removed_at' is not null then
          coalesce((eh->>(incoming->>'sync_writer'))::bigint,0) < (incoming->>'sync_version')::bigint
        else
          coalesce((ih->>(existing->>'sync_writer'))::bigint,0) >= (existing->>'sync_version')::bigint
      end;
    end if;
  end if;
  -- An upgrade baseline cannot override an explicit archive or restore
  if p_table='category_states' and
     (incoming->>'is_baseline')::boolean <> (existing->>'is_baseline')::boolean then
    winner := not (incoming->>'is_baseline')::boolean;
  end if;
  -- Only incomparable histories with different user content are conflicts
  if not incoming_covers and not existing_covers and public.trackstudy_content(incoming)<>public.trackstudy_content(existing) then
    insert into public.sync_conflicts(user_id,table_name,record_id,version,writer,payload)
    values(owner_id,p_table,canonical,
      ((case when winner then existing else incoming end)->>'sync_version')::bigint,
      (case when winner then existing else incoming end)->>'sync_writer',
      case when winner then existing else incoming end) on conflict do nothing;
  end if;
  if not winner then
    if joined <> existing->'sync_history' then
      execute format('update public.%I t set sync_history=$1 where id=$2 and user_id=$3 returning to_jsonb(t)',p_table)
        into existing using joined,canonical,owner_id;
    end if;
    return existing;
  end if;
  if p_table='entries' and (incoming->>'amount',incoming->>'goal_id') is distinct from (existing->>'amount',existing->>'goal_id') then
    raise exception 'Ledger amount and weekly goal are immutable; undo the original and add a new entry';
  end if;
  if p_table='weekly_goals' and (incoming->>'measurement',incoming->>'unit') is distinct from (existing->>'measurement',existing->>'unit')
    and exists(select 1 from public.entries where user_id=owner_id and goal_id=canonical) then
    raise exception 'Cannot reinterpret a weekly goal that contains entries';
  end if;
  incoming := incoming || jsonb_build_object('sync_history',joined);
  select string_agg(format('%I=r.%I',column_name,column_name),',') into assignments from information_schema.columns
    where table_schema='public' and table_name=p_table and column_name not in ('id','user_id','created_at','revision');
  execute format('update public.%I t set %s from jsonb_populate_record(null::public.%I,$1) r where t.id=$2 and t.user_id=$3 returning to_jsonb(t)',p_table,assignments,p_table)
    into result using incoming,canonical,owner_id;
  return result;
end;
$$;

commit;
