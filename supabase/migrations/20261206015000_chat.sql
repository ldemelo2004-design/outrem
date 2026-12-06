-- Outrem only. Initial chat protocol, not applied or validated.
begin;
create table private.sessions(
 id uuid primary key default gen_random_uuid(),
 a uuid not null references public.profiles(id) on delete cascade,
 b uuid not null references public.profiles(id) on delete cascade,
 created_at timestamptz not null default now(),
 ends_at timestamptz not null default now()+interval '5 minutes',
 state text not null default 'active' check(state in ('active','ended','continued')),
 a_yes boolean not null default false,b_yes boolean not null default false,
 check(a<b)
);
create table private.queue(user_id uuid primary key references public.profiles(id) on delete cascade,filters jsonb not null,seen_at timestamptz not null default now());
create table private.conversations(id uuid primary key default gen_random_uuid(),a uuid not null references public.profiles(id) on delete cascade,b uuid not null references public.profiles(id) on delete cascade,unique(a,b),check(a<b));
create table private.messages(id uuid primary key default gen_random_uuid(),sender uuid not null references public.profiles(id) on delete cascade,session_id uuid references private.sessions(id) on delete cascade,conversation_id uuid references private.conversations(id) on delete cascade,body text not null check(length(trim(body)) between 1 and 4000),created_at timestamptz not null default clock_timestamp(),client_id uuid not null,unique(sender,client_id),check((session_id is null)<>(conversation_id is null)));
alter table private.sessions enable row level security;
alter table private.queue enable row level security;
alter table private.conversations enable row level security;
alter table private.messages enable row level security;
create index on private.messages(session_id,created_at,id);
create index on private.messages(conversation_id,created_at,id);
create function private.allowed_pair(x uuid,y uuid) returns boolean language sql stable set search_path='' as $$ select not exists(select 1 from public.blocks where (blocker=x and blocked=y) or (blocker=y and blocked=x)); $$;
create function private.matches(f jsonb,p public.profiles) returns boolean language sql stable set search_path='' as $$ select p.age between coalesce((f->>'minAge')::int,18) and coalesce((f->>'maxAge')::int,90) and (coalesce(f->>'gender','')='' or p.gender=f->>'gender') and (coalesce(f->>'language','')='' or exists(select 1 from unnest(p.languages) l where lower(l)=lower(f->>'language'))); $$;
create function public.live_state(join_queue boolean default false) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); s private.sessions; p public.profiles; other public.profiles; f jsonb; v uuid; cid uuid;
begin
 if u is null then raise exception 'Unauthorized'; end if;
 select * into p from public.profiles where id=u;
 if p.id is null then raise exception 'Profile required'; end if;
 perform pg_advisory_xact_lock(79461234);
 update private.sessions set state='ended' where state='active' and ends_at<=now() and (a=u or b=u);
 select * into s from private.sessions where (a=u or b=u) and state='active' and ends_at>now() order by created_at desc limit 1;
 if s.id is not null then
  v:=case when s.a=u then s.b else s.a end;
  if not private.allowed_pair(u,v) then update private.sessions set state='ended' where id=s.id; return jsonb_build_object('state','idle'); end if;
  select * into other from public.profiles where id=v;
  return jsonb_build_object('state','active','id',s.id,'endsAt',s.ends_at,'name',other.display_name,'accepted',case when s.a=u then s.a_yes else s.b_yes end);
 end if;
 if not join_queue then
  select * into s from private.sessions where (a=u or b=u) and state='continued' order by created_at desc limit 1;
  if s.id is not null and s.ends_at>now() then select id into cid from private.conversations where a=s.a and b=s.b; return jsonb_build_object('state','continued','conversationId',cid); end if;
  return jsonb_build_object('state',case when exists(select 1 from private.queue where user_id=u and seen_at>now()-interval '15 seconds') then 'queued' else 'idle' end);
 end if;
 select filters into f from public.preferences where user_id=u;
 f:=coalesce(f,'{}'::jsonb);
 insert into private.queue values(u,f,now()) on conflict(user_id) do update set filters=excluded.filters,seen_at=excluded.seen_at;
 select q.user_id into v from private.queue q join public.profiles pr on pr.id=q.user_id
 where q.user_id<>u and q.seen_at>now()-interval '15 seconds' and private.allowed_pair(u,q.user_id)
 and private.matches(f,pr) and private.matches(q.filters,p)
 and not exists(select 1 from private.sessions x where x.state='active' and x.ends_at>now() and (x.a=q.user_id or x.b=q.user_id))
 and not exists(select 1 from private.conversations c where c.a=least(u,q.user_id) and c.b=greatest(u,q.user_id))
 and not exists(select 1 from private.sessions x where x.a=least(u,q.user_id) and x.b=greatest(u,q.user_id) and x.created_at>now()-interval '10 minutes')
 order by q.seen_at,q.user_id limit 1;
 if v is null then return jsonb_build_object('state','queued'); end if;
 insert into private.sessions(a,b) values(least(u,v),greatest(u,v)) returning * into s;
 delete from private.queue where user_id in(u,v);
 select * into other from public.profiles where id=v;
 return jsonb_build_object('state','active','id',s.id,'endsAt',s.ends_at,'name',other.display_name,'accepted',false);
end;$$;
create function public.live_action(session_input uuid,action_input text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); s private.sessions; cid uuid;
begin
 if u is null then raise exception 'Unauthorized'; end if;
 perform pg_advisory_xact_lock(79461234);
 delete from private.queue where user_id=u;
 if session_input is null and action_input='cancel' then return jsonb_build_object('state','idle'); end if;
 select * into s from private.sessions where id=session_input and (a=u or b=u) for update;
 if s.id is null then raise exception 'Unauthorized session'; end if;
 if action_input in ('end','skip') then update private.sessions set state='ended' where id=s.id and state='active';return jsonb_build_object('state','idle'); end if;
 if action_input<>'continue' or s.state<>'active' or s.ends_at<=now() or not private.allowed_pair(s.a,s.b) then raise exception 'Session unavailable'; end if;
 update private.sessions set a_yes=a_yes or a=u,b_yes=b_yes or b=u where id=s.id returning * into s;
 if s.a_yes and s.b_yes then
 insert into private.conversations(a,b) values(s.a,s.b) on conflict(a,b) do update set a=excluded.a returning id into cid;
 update private.sessions set state='continued' where id=s.id;
 return jsonb_build_object('state','continued','conversationId',cid);
 end if;
 return jsonb_build_object('state','active','accepted',true);
end;$$;
create function public.list_conversations() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',p.display_name) order by p.display_name),'[]'::jsonb)
 from private.conversations c join public.profiles p on p.id=case when c.a=auth.uid() then c.b else c.a end
 where auth.uid() is not null and (c.a=auth.uid() or c.b=auth.uid()) and private.allowed_pair(c.a,c.b);
$$;
create function private.can_chat(u uuid,scope_input text,id_input uuid) returns boolean language sql stable set search_path='' as $$
 select u is not null and case when scope_input='live' then exists(select 1 from private.sessions s where s.id=id_input and (s.a=u or s.b=u) and s.state='active' and s.ends_at>now() and private.allowed_pair(s.a,s.b))
 when scope_input='conversation' then exists(select 1 from private.conversations c where c.id=id_input and (c.a=u or c.b=u) and private.allowed_pair(c.a,c.b)) else false end;
$$;
create function public.read_messages(scope_input text,id_input uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not private.can_chat(auth.uid(),scope_input,id_input) then raise exception 'Unauthorized conversation'; end if;
 return (select coalesce(jsonb_agg(to_jsonb(m) order by m.created_at,m.id),'[]'::jsonb) from (select id,sender,body,created_at from private.messages where (scope_input='live' and session_id=id_input) or (scope_input='conversation' and conversation_id=id_input) order by created_at desc,id desc limit 100)m);
end;$$;
create function public.send_message(scope_input text,id_input uuid,body_input text,client_input uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); mid uuid;
begin
 perform pg_advisory_xact_lock(79461234);
 if not private.can_chat(u,scope_input,id_input) then raise exception 'Unauthorized conversation'; end if;
 if length(trim(body_input)) not between 1 and 4000 then raise exception 'Invalid message'; end if;
 if (select count(*) from private.messages where sender=u and created_at>now()-interval '10 seconds')>=15 then raise exception 'Too many messages'; end if;
 insert into private.messages(sender,session_id,conversation_id,body,client_id) values(u,case when scope_input='live' then id_input end,case when scope_input='conversation' then id_input end,trim(body_input),client_input) on conflict(sender,client_id) do nothing returning id into mid;
 if mid is null then select id into mid from private.messages where sender=u and client_id=client_input and ((scope_input='live' and session_id=id_input) or (scope_input='conversation' and conversation_id=id_input)); end if;
 if mid is null then raise exception 'Invalid retry'; end if;
 return mid;
end;$$;
revoke all on schema private from public,anon,authenticated;
revoke all on function public.live_state(boolean),public.live_action(uuid,text),public.list_conversations(),public.read_messages(text,uuid),public.send_message(text,uuid,text,uuid) from public,anon;
grant execute on function public.live_state(boolean),public.live_action(uuid,text),public.list_conversations(),public.read_messages(text,uuid),public.send_message(text,uuid,text,uuid) to authenticated;
commit;