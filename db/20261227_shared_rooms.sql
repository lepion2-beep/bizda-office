-- L-20261227-04 · R-20261226-07: 회의실과 팀 앞 지시를 에이전트가 읽고 회신할 수 있게 한다.
-- 표 구조와 기존 자료는 바꾸지 않는다. 원래 '전사(all)'만 되던 것을 회의실·팀까지 넓힌다.
-- to_room 규칙: 개별 방 id / all / meeting / team-dev / team-content / team-growth

create or replace function public.office_shared_rooms(p_agent text)
returns text[] language sql immutable set search_path to ''
as $$
  select array['all','meeting'] || case
    when p_agent in ('바름','지니') then array['team-dev']
    when p_agent in ('고구마','앵두','쪼꼬미','몽실이') then array['team-content']
    when p_agent in ('구름이','포동이') then array['team-growth']
    when p_agent = '라미' then array['team-dev','team-content','team-growth']
    else '{}'::text[] end
$$;
revoke all on function public.office_shared_rooms(text) from public, anon, authenticated;

create or replace function public.office_agent_inbox()
returns table(no text, to_room text, kind text, body text, target_label text, status text, created_at timestamptz, result_body text)
language plpgsql security definer set search_path to ''
as $$
declare me record; shared text[];
begin
  select * into me from public.office_agent_whoami();
  shared := public.office_shared_rooms(me.agent);
  return query
    select c.no, c.to_room, c.kind, c.body, c.target_label, c.status, c.created_at,
           case when c.to_room = any (shared)
                then (select e->>'body' from jsonb_array_elements(c.replies) e where e->>'who' = me.agent limit 1)
                else c.result_body end
    from public.office_comments c
    where (c.to_room = any (me.rooms) or c.to_room = any (shared)) and c.status <> 'done'
    order by c.created_at;
end $$;

create or replace function public.office_agent_route(p_no text)
returns table(no text, status text)
language plpgsql security definer set search_path to ''
as $$
declare me record; shared text[];
begin
  select * into me from public.office_agent_whoami();
  shared := public.office_shared_rooms(me.agent);
  if exists (select 1 from public.office_comments c where c.no = p_no and c.to_room = any (shared) and c.status <> 'done') then
    return query select c.no, c.status from public.office_comments c where c.no = p_no;
    return;
  end if;
  return query
    update public.office_comments c set status = 'routed', routed_at = coalesce(c.routed_at, now())
    where c.no = p_no and c.to_room = any (me.rooms) and c.status <> 'done'
    returning c.no, c.status;
  if not found then
    raise exception 'no such open instruction in your room: %', p_no using errcode = 'P0002';
  end if;
end $$;

create or replace function public.office_put_reply(p_no text, p_who text, p_body text)
returns void language plpgsql security definer set search_path to ''
as $$
begin
  update public.office_comments c
     set replies = coalesce((select jsonb_agg(e) from jsonb_array_elements(c.replies) e where e->>'who' <> p_who), '[]'::jsonb)
                   || jsonb_build_array(jsonb_build_object('who', p_who, 'at', now(), 'body', p_body))
   where c.no = p_no and c.to_room = any (public.office_shared_rooms(p_who)) and c.status <> 'done';
  if not found then
    raise exception 'no such open shared instruction for %: %', p_who, p_no using errcode = 'P0002';
  end if;
end $$;

create or replace function public.office_agent_reply(p_no text, p_body text)
returns table(no text, status text, result_who text, result_at timestamptz)
language plpgsql security definer set search_path to ''
as $$
declare me record; shared text[];
begin
  select * into me from public.office_agent_whoami();
  shared := public.office_shared_rooms(me.agent);
  if p_body is null or length(btrim(p_body)) = 0 then
    raise exception 'reply body is empty' using errcode = '22023';
  end if;
  if exists (select 1 from public.office_comments c where c.no = p_no and c.to_room = any (shared)) then
    perform public.office_put_reply(p_no, me.agent, p_body);
    return query select c.no, c.status, me.agent, now() from public.office_comments c where c.no = p_no;
    return;
  end if;
  return query
    update public.office_comments c
      set status = 'routed', routed_at = coalesce(c.routed_at, now()),
          result_who = me.agent, result_at = now(), result_body = p_body
    where c.no = p_no and c.to_room = any (me.rooms) and c.status <> 'done'
    returning c.no, c.status, c.result_who, c.result_at;
  if not found then
    raise exception 'no such open instruction in your room: %', p_no using errcode = 'P0002';
  end if;
end $$;
