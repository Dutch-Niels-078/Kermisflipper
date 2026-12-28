-- Kermisflipper: plak dit hele bestand in Supabase > SQL Editor en klik op Run.
-- Pas eerst op de regel hieronder de pincode aan (4 cijfers).
create table if not exists public.kf_pin (pin text not null);
insert into public.kf_pin select '0000'     -- <== JOUW PINCODE (blijft staan als je dit bestand nog eens uitvoert)
where not exists (select 1 from public.kf_pin);

create table if not exists public.kf_scores (
  theme text not null check (theme in ('snoep','rad','spook','circus','bots','olie')),
  name_key text not null,
  name text not null check (char_length(name) between 1 and 16),
  score integer not null check (score between 1 and 10000000),
  slow boolean not null default false,
  primary key (theme, name_key)
);
create table if not exists public.kf_fail (ip text, at timestamptz not null default now());

-- niemand kan rechtstreeks bij de tabellen, alleen via de functies hieronder
alter table public.kf_pin enable row level security;
alter table public.kf_scores enable row level security;
alter table public.kf_fail enable row level security;
revoke all on public.kf_pin, public.kf_scores, public.kf_fail from anon, authenticated;

-- controleert de pincode en remt gokken af (10 fouten per uur per bezoeker, 300 in totaal)
create or replace function public.kf_check(p_pin text) returns text
language plpgsql security definer set search_path = public as $$
declare h json := nullif(current_setting('request.headers', true), '')::json;
        v_ip text := coalesce(h->>'cf-connecting-ip', h->>'x-forwarded-for', 'onbekend');
begin
  if (select count(*) from kf_fail where ip = v_ip and at > now() - interval '1 hour') >= 10
     or (select count(*) from kf_fail where at > now() - interval '1 hour') >= 300 then return 'wacht'; end if;
  if exists (select 1 from kf_pin where pin = p_pin) then return 'ok'; end if;
  insert into kf_fail(ip) values (v_ip);
  return 'fout';
end $$;

create or replace function public.kf_top(p_pin text, p_theme text) returns json
language plpgsql security definer set search_path = public as $$
declare s text := kf_check(p_pin);
begin
  if s <> 'ok' then return json_build_object('status', s); end if;
  return json_build_object('status', 'ok', 'list', coalesce((select json_agg(t) from (
    select name as n, score as s, slow from kf_scores where theme = p_theme order by score desc limit 10) t), '[]'::json));
end $$;

create or replace function public.kf_add(p_pin text, p_theme text, p_name text, p_score integer, p_slow boolean) returns text
language plpgsql security definer set search_path = public as $$
declare s text := kf_check(p_pin); v_name text := left(btrim(p_name), 16);
begin
  if s <> 'ok' then return s; end if;
  insert into kf_scores as k (theme, name_key, name, score, slow)
  values (p_theme, lower(v_name), v_name, p_score, p_slow)
  on conflict (theme, name_key) do update
    set score = excluded.score, slow = excluded.slow, name = excluded.name
    where excluded.score > k.score;
  return 'ok';
end $$;

-- totaal: ieders beste score per kraam bij elkaar opgeteld
create or replace function public.kf_total(p_pin text) returns json
language plpgsql security definer set search_path = public as $$
declare s text := kf_check(p_pin);
begin
  if s <> 'ok' then return json_build_object('status', s); end if;
  return json_build_object('status', 'ok', 'list', coalesce((select json_agg(t) from (
    select max(name) as n, sum(score) as s, bool_or(slow) as slow from kf_scores group by name_key order by sum(score) desc limit 10) t), '[]'::json));
end $$;

revoke all on function public.kf_total(text) from public;
grant execute on function public.kf_total(text) to anon;
revoke all on function public.kf_check(text), public.kf_top(text,text), public.kf_add(text,text,text,integer,boolean) from public;
grant usage on schema public to anon;
grant execute on function public.kf_check(text), public.kf_top(text,text), public.kf_add(text,text,text,integer,boolean) to anon;
