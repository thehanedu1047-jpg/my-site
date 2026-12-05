-- =====================================================================
--  📋 게시판 (Supabase SQL Editor에 통째로 붙여 넣고 Run)
--  · 로그인한 사람만 글과 댓글을 보고 쓸 수 있음
--  · 화면은 표를 직접 읽지 못하고, 아래 함수만 부를 수 있음
--    → 함수는 화면에 쓰는 값(제목·내용·글쓴이 학번·시간·내 글인지)만 돌려줌
--    → 계정 고유번호(user_id) 같은 값은 브라우저로 나가지 않음
--  · 글쓴이(학번)와 작성 시간은 서버가 정함 → 남의 학번으로 위장 불가
--  · 내 글만 고치기/지우기, 내 댓글만 지우기
--  · 여러 번 실행해도 괜찮음 (이미 쓴 글은 그대로 남음)
-- =====================================================================

-- 1) 표
create table if not exists public.posts (
  id          bigint generated always as identity primary key,
  user_id     uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  author      text        not null default '',
  title       text        not null check (char_length(btrim(title)) between 1 and 100),
  content     text        not null check (char_length(btrim(content)) between 1 and 5000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz
);
create index if not exists posts_created_at_idx on public.posts (created_at desc);

create table if not exists public.comments (
  id          bigint generated always as identity primary key,
  post_id     bigint      not null references public.posts(id) on delete cascade,
  user_id     uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  author      text        not null default '',
  content     text        not null check (char_length(btrim(content)) between 1 and 1000),
  created_at  timestamptz not null default now()
);
create index if not exists comments_post_id_idx on public.comments (post_id, created_at);

-- 2) 글쓴이·시간 자동 기록 (글쓴이 = 로그인 이메일 "학번@students.invalid"의 @ 앞부분)
create or replace function public.board_stamp()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.user_id    := auth.uid();
    new.author     := split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 1);
    new.created_at := now();
    if tg_table_name = 'posts' then new.updated_at := null; end if;
  else  -- UPDATE: 제목·내용만 바뀜
    new.id := old.id; new.user_id := old.user_id; new.author := old.author;
    new.created_at := old.created_at; new.updated_at := now();
  end if;
  return new;
end; $$;

drop trigger if exists posts_stamp on public.posts;
create trigger posts_stamp before insert or update on public.posts
  for each row execute function public.board_stamp();
drop trigger if exists comments_stamp on public.comments;
create trigger comments_stamp before insert on public.comments
  for each row execute function public.board_stamp();

-- 3) 표는 화면에서 직접 못 건드리게 잠금 (RLS는 켜 두고, 권한은 모두 회수)
alter table public.posts    enable row level security;
alter table public.comments enable row level security;
drop policy if exists "로그인하면 글 보기"   on public.posts;
drop policy if exists "로그인하면 글 쓰기"   on public.posts;
drop policy if exists "내 글만 고치기"       on public.posts;
drop policy if exists "내 글만 지우기"       on public.posts;
drop policy if exists "로그인하면 댓글 보기" on public.comments;
drop policy if exists "로그인하면 댓글 쓰기" on public.comments;
drop policy if exists "내 댓글만 지우기"     on public.comments;
revoke all on public.posts, public.comments from public, anon, authenticated;

-- 4) 화면이 부르는 함수 (로그인한 사람만)
create or replace function public.board_me() returns uuid
language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요' using errcode = '28000'; end if;
  return auth.uid();
end; $$;

-- 목록: 번호 · 제목 · 글쓴이 · 시간 · 댓글 수 · 내 글인지
create or replace function public.board_list(p_offset int default 0, p_limit int default 20)
returns table (id bigint, title text, author text, created_at timestamptz, updated_at timestamptz, comment_count int, is_mine boolean)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.board_me();
begin
  return query
    select p.id, p.title, p.author, p.created_at, p.updated_at,
           (select count(*)::int from public.comments c where c.post_id = p.id),
           p.user_id = me
    from public.posts p
    order by p.created_at desc, p.id desc
    offset greatest(p_offset, 0) limit least(greatest(p_limit, 1), 50);
end; $$;

-- 자세히 보기
create or replace function public.board_post(p_id bigint)
returns table (id bigint, title text, content text, author text, created_at timestamptz, updated_at timestamptz, is_mine boolean)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.board_me();
begin
  return query
    select p.id, p.title, p.content, p.author, p.created_at, p.updated_at, p.user_id = me
    from public.posts p where p.id = p_id;
end; $$;

-- 댓글: 번호 · 글쓴이 · 내용 · 시간 · 내 댓글인지 · 글쓴이가 단 댓글인지
create or replace function public.board_comments(p_post_id bigint)
returns table (id bigint, author text, content text, created_at timestamptz, is_mine boolean, is_post_author boolean)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.board_me();
begin
  return query
    select c.id, c.author, c.content, c.created_at, c.user_id = me, c.user_id = p.user_id
    from public.comments c join public.posts p on p.id = c.post_id
    where c.post_id = p_post_id
    order by c.created_at, c.id;
end; $$;

-- 글 쓰기 → 새 글 번호
create or replace function public.board_write(p_title text, p_content text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare me uuid := public.board_me(); new_id bigint;
begin
  insert into public.posts (title, content) values (btrim(p_title), btrim(p_content)) returning posts.id into new_id;
  return new_id;
end; $$;

-- 내 글 고치기 → 고친 글 번호 (내 글이 아니면 null)
create or replace function public.board_edit(p_id bigint, p_title text, p_content text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare me uuid := public.board_me(); done_id bigint;
begin
  update public.posts set title = btrim(p_title), content = btrim(p_content)
   where posts.id = p_id and posts.user_id = me returning posts.id into done_id;
  return done_id;
end; $$;

-- 내 글 지우기 (댓글도 함께) → 지웠으면 true
create or replace function public.board_delete(p_id bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare me uuid := public.board_me();
begin
  delete from public.posts where posts.id = p_id and posts.user_id = me;
  return found;
end; $$;

-- 댓글 쓰기 → 새 댓글 번호
create or replace function public.comment_write(p_post_id bigint, p_content text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare me uuid := public.board_me(); new_id bigint;
begin
  if not exists (select 1 from public.posts where posts.id = p_post_id) then
    raise exception '지워졌거나 없는 글이에요' using errcode = 'P0002';
  end if;
  insert into public.comments (post_id, content) values (p_post_id, btrim(p_content)) returning comments.id into new_id;
  return new_id;
end; $$;

-- 내 댓글 지우기 → 지웠으면 true
create or replace function public.comment_delete(p_id bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare me uuid := public.board_me();
begin
  delete from public.comments where comments.id = p_id and comments.user_id = me;
  return found;
end; $$;

-- 5) 함수 실행 권한: 로그인한 사람(authenticated)만
revoke all on function public.board_stamp() from public, anon, authenticated;
revoke all on function public.board_me() from public, anon;
revoke all on function public.board_list(int, int), public.board_post(bigint), public.board_comments(bigint),
  public.board_write(text, text), public.board_edit(bigint, text, text), public.board_delete(bigint),
  public.comment_write(bigint, text), public.comment_delete(bigint) from public, anon;
grant execute on function public.board_me(), public.board_list(int, int), public.board_post(bigint), public.board_comments(bigint),
  public.board_write(text, text), public.board_edit(bigint, text, text), public.board_delete(bigint),
  public.comment_write(bigint, text), public.comment_delete(bigint) to authenticated;

-- 6) 점검: public 스키마의 모든 표와 RLS 상태 (결과 창에 표로 나옴)
--    rls_on 이 모두 true 이고, anon/authenticated 권한 칸이 비어 있으면 정상
select c.relname as table_name,
       c.relrowsecurity as rls_on,
       coalesce((select string_agg(distinct privilege_type, ',') from information_schema.role_table_grants g
                  where g.table_schema = 'public' and g.table_name = c.relname and g.grantee = 'anon'), '') as anon_grants,
       coalesce((select string_agg(distinct privilege_type, ',') from information_schema.role_table_grants g
                  where g.table_schema = 'public' and g.table_name = c.relname and g.grantee = 'authenticated'), '') as authenticated_grants
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm')
order by 1;
