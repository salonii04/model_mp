-- ============================================================
-- Mood Tracker — v2 Schema Migration
-- Safe to run over v1 (uses IF NOT EXISTS / ADD COLUMN IF NOT EXISTS)
-- ============================================================

create extension if not exists "pgcrypto";

-- ── 1. chat_sessions (existing + new column) ─────────────────
create table if not exists chat_sessions (
  id           uuid primary key default gen_random_uuid(),
  user_id      text not null,
  created_at   timestamptz not null default now()
);
alter table chat_sessions
  add column if not exists session_date date not null default current_date;

create index if not exists chat_sessions_user_id_idx
  on chat_sessions (user_id, session_date desc);

-- ── 2. chat_messages (existing) ──────────────────────────────
create table if not exists chat_messages (
  id          uuid primary key default gen_random_uuid(),
  session_id  uuid not null references chat_sessions(id) on delete cascade,
  role        text not null check (role in ('user', 'assistant')),
  content     text not null,
  created_at  timestamptz not null default now()
);
create index if not exists chat_messages_session_id_idx
  on chat_messages (session_id, created_at asc);

-- ── 3. journal_entries (existing + new columns) ──────────────
create table if not exists journal_entries (
  id            uuid primary key default gen_random_uuid(),
  user_id       text not null,
  summary_text  text not null,
  current_mood  text,  -- kept for backward compat, prefer end_mood
  mood_improved boolean not null default false,
  is_auto_saved boolean not null default true,
  created_at    timestamptz not null default now()
);
alter table journal_entries
  add column if not exists start_mood text,
  add column if not exists end_mood   text;

create index if not exists journal_entries_user_id_idx
  on journal_entries (user_id, created_at desc);

-- ── 4. users (NEW) ───────────────────────────────────────────
-- id = Firebase UID (text, not uuid, because Firebase UIDs are strings)
create table if not exists users (
  id                text primary key,
  xp                int not null default 0,
  last_checkin_date date,
  created_at        timestamptz not null default now()
);

-- ── 5. user_traits (NEW) ─────────────────────────────────────
create table if not exists user_traits (
  user_id    text primary key references users(id) on delete cascade,
  traits     jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- ── 6. user_garden_items (NEW) ───────────────────────────────
create table if not exists user_garden_items (
  id         uuid primary key default gen_random_uuid(),
  user_id    text not null references users(id) on delete cascade,
  item_name  text not null,
  bought_at  timestamptz not null default now()
);
create index if not exists garden_items_user_id_idx
  on user_garden_items (user_id, bought_at desc);

-- ── Row Level Security ───────────────────────────────────────
-- Backend uses SERVICE-ROLE key → bypasses RLS automatically.
-- RLS enabled so anon/public keys can never read others' data.
alter table chat_sessions    enable row level security;
alter table chat_messages    enable row level security;
alter table journal_entries  enable row level security;
alter table users            enable row level security;
alter table user_traits      enable row level security;
alter table user_garden_items enable row level security;
