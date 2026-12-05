-- =====================================================================
--  📋 게시판 (Supabase SQL Editor에 통째로 붙여 넣고 Run)
--  · 로그인한 사람만 글과 댓글을 보고 쓸 수 있음
--  · 글쓴이(학번)와 작성 시간은 서버가 자동으로 채움 → 남의 학번으로 위장 불가
--  · 내 글만 고치기/지우기, 내 댓글만 지우기
--  · 여러 번 실행해도 괜찮음
-- =====================================================================

-- 1) 글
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

-- 2) 댓글 (글을 지우면 댓글도 함께 지워짐)
create table if not exists public.comments (
  id          bigint generated always as identity primary key,
  post_id     bigint      not null references public.posts(id) on delete cascade,
  user_id     uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  author      text        not null default '',
  content     text        not null check (char_length(btrim(content)) between 1 and 1000),
  created_at  timestamptz not null default now()
);
create index if not exists comments_post_id_idx on public.comments (post_id, created_at);

-- 3) 글쓴이·시간 자동 기록
--    글쓴이 = 로그인 계정 이메일(학번@students.invalid)의 @ 앞부분
create or replace function public.board_stamp()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.user_id    := auth.uid();
    new.author     := split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 1);
    new.created_at := now();
    if tg_table_name = 'posts' then new.updated_at := null; end if;
  else  -- UPDATE: 제목·내용만 바꿀 수 있음
    new.id         := old.id;
    new.user_id    := old.user_id;
    new.author     := old.author;
    new.created_at := old.created_at;
    new.updated_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists posts_stamp on public.posts;
create trigger posts_stamp before insert or update on public.posts
  for each row execute function public.board_stamp();

drop trigger if exists comments_stamp on public.comments;
create trigger comments_stamp before insert on public.comments
  for each row execute function public.board_stamp();

-- 4) 보안 규칙 (RLS) — 로그인한 사람만, 고치기·지우기는 본인 것만
alter table public.posts    enable row level security;
alter table public.comments enable row level security;

drop policy if exists "로그인하면 글 보기"   on public.posts;
drop policy if exists "로그인하면 글 쓰기"   on public.posts;
drop policy if exists "내 글만 고치기"       on public.posts;
drop policy if exists "내 글만 지우기"       on public.posts;
create policy "로그인하면 글 보기" on public.posts for select to authenticated using (true);
create policy "로그인하면 글 쓰기" on public.posts for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy "내 글만 고치기" on public.posts for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "내 글만 지우기" on public.posts for delete to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "로그인하면 댓글 보기" on public.comments;
drop policy if exists "로그인하면 댓글 쓰기" on public.comments;
drop policy if exists "내 댓글만 지우기"     on public.comments;
create policy "로그인하면 댓글 보기" on public.comments for select to authenticated using (true);
create policy "로그인하면 댓글 쓰기" on public.comments for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy "내 댓글만 지우기" on public.comments for delete to authenticated
  using (user_id = (select auth.uid()));

-- 5) 권한 — 로그인 안 한 사람(anon)은 아예 접근 불가
revoke all on public.posts, public.comments from anon;
grant select, insert, update, delete on public.posts    to authenticated;
grant select, insert, delete         on public.comments to authenticated;
