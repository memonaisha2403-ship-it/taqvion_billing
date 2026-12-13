create schema auth;create table auth.users(id uuid primary key default gen_random_uuid(),email text unique);
create function auth.uid() returns uuid language sql stable as $$select nullif(coalesce(current_setting('request.jwt.claims',true),'{}')::json->>'sub','')::uuid$$;
create role anon nologin;create role authenticated nologin;create role authenticator login password 'pw' noinherit;grant anon,authenticated to authenticator;
