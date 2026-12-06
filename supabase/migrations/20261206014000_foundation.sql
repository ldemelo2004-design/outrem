-- Apply ONLY to a dedicated Outrem project. Not yet executed.
begin;
create schema if not exists private;
create table public.profiles(
 id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null check(char_length(display_name) between 1 and 60),
 username text not null unique check(username ~ '^[a-z0-9_]{3,24}$'),
 age integer not null check(age between 18 and 90),
 gender text not null default '' check(gender in ('','woman','man','other')),
 bio text not null default '' check(char_length(bio)<=300),
 languages text[] not null default '{}' check(cardinality(languages)<=12)
);
create table private.birth_dates(user_id uuid primary key references auth.users(id) on delete cascade,birth_date date not null);
create table public.preferences(user_id uuid primary key references auth.users(id) on delete cascade, revision integer not null default 1, filters jsonb not null);
create table public.blocks(blocker uuid references auth.users(id) on delete cascade,blocked uuid references auth.users(id) on delete cascade,primary key(blocker,blocked),check(blocker<>blocked));
alter table public.profiles enable row level security;
alter table public.preferences enable row level security;
alter table public.blocks enable row level security;
alter table private.birth_dates enable row level security;
revoke all on public.profiles,public.preferences,public.blocks from anon,authenticated;
grant select on public.profiles,public.preferences to authenticated;
create policy own_profile on public.profiles for select to authenticated using(id=(select auth.uid()));
create policy own_preferences on public.preferences for select to authenticated using(user_id=(select auth.uid()));
create function public.save_profile(display_name_input text,username_input text,birth_date_input date,gender_input text,bio_input text,languages_input text[]) returns public.profiles language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); d date; years integer; result public.profiles;
begin
 if u is null then raise exception 'Unauthorized'; end if;
 select birth_date into d from private.birth_dates where user_id=u;
 if d is null then
  d:=birth_date_input;
  if d is null then raise exception 'Birth date required'; end if;
  years:=extract(year from age(current_date,d));
  if years not between 18 and 90 then raise exception 'Age not allowed'; end if;
  insert into private.birth_dates values(u,d);
 end if;
 years:=extract(year from age(current_date,d));
 if years not between 18 and 90 then raise exception 'Age not allowed'; end if;
 insert into public.profiles values(u,trim(display_name_input),lower(trim(username_input)),years,gender_input,bio_input,languages_input)
 on conflict(id) do update set display_name=excluded.display_name,username=excluded.username,age=excluded.age,gender=excluded.gender,bio=excluded.bio,languages=excluded.languages returning * into result;
 return result;
end;$$;
create function public.save_preferences(expected_revision integer,new_filters jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r public.preferences;
begin
 if u is null or not exists(select 1 from public.profiles where id=u) then raise exception 'Unauthorized'; end if;
 if jsonb_typeof(new_filters) is distinct from 'object' or jsonb_typeof(new_filters->'minAge') is distinct from 'number' or jsonb_typeof(new_filters->'maxAge') is distinct from 'number' or jsonb_typeof(new_filters->'gender') is distinct from 'string' or jsonb_typeof(new_filters->'language') is distinct from 'string' then raise exception 'Invalid filters'; end if;
 if (new_filters->>'minAge')::integer not between 18 and 90 or (new_filters->>'maxAge')::integer not between 18 and 90 or (new_filters->>'minAge')::integer>(new_filters->>'maxAge')::integer or new_filters->>'gender' not in ('','woman','man','other') or length(new_filters->>'language')>40 then raise exception 'Invalid filters'; end if;
 if expected_revision=0 then
 insert into public.preferences(user_id,filters) values(u,new_filters) on conflict do nothing returning * into r;
 else
 update public.preferences set filters=new_filters,revision=revision+1 where user_id=u and revision=expected_revision returning * into r;
 end if;
 if r.user_id is null then raise exception 'Preferências alteradas em outro dispositivo. Recarregue antes de aplicar.'; end if;
 return jsonb_build_object('revision',r.revision,'filters',r.filters);
end;$$;
create function public.discover_people(criteria jsonb) returns setof public.profiles language sql stable security definer set search_path='' as $$
 select p.* from public.profiles p join private.birth_dates d on d.user_id=p.id
 where auth.uid() is not null and exists(select 1 from public.profiles where id=auth.uid()) and p.id<>auth.uid()
 and extract(year from age(current_date,d.birth_date)) between greatest(18,coalesce((criteria->>'minAge')::integer,18)) and least(90,coalesce((criteria->>'maxAge')::integer,90))
 and (coalesce(criteria->>'gender','')='' or p.gender=criteria->>'gender')
 and (coalesce(criteria->>'language','')='' or exists(select 1 from unnest(p.languages) l where lower(l)=lower(criteria->>'language')))
 and not exists(select 1 from public.blocks b where (b.blocker=auth.uid() and b.blocked=p.id) or (b.blocked=auth.uid() and b.blocker=p.id))
 order by p.username limit 50;
$$;
revoke all on function public.save_profile(text,text,date,text,text,text[]) from public,anon;
revoke all on function public.save_preferences(integer,jsonb) from public,anon;
revoke all on function public.discover_people(jsonb) from public,anon;
grant execute on function public.save_profile(text,text,date,text,text,text[]),public.save_preferences(integer,jsonb),public.discover_people(jsonb) to authenticated;
commit;