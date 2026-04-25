-- ============================================================
-- Mood Tracker — Supabase Schema Migration
-- Project: jnvxhpjxktynvkqrjrfa
-- ============================================================

-- Enable pgcrypto for gen_random_uuid()
create extension if not exists "pgcrypto";

-- ── 1. chat_sessions ─────────────────────────────────────────
-- One row per user per day. Pip uses this to group messages.
create table if not exists chat_sessions (
  id          uuid primary key default gen_random_uuid(),
  user_id     text not null,
  created_at  timestamptz not null default now()
);

create index if not exists chat_sessions_user_id_idx
  on chat_sessions (user_id, created_at desc);

-- ── 2. chat_messages ─────────────────────────────────────────
-- Every user ↔ Pip exchange is stored here.
create table if not exists chat_messages (
  id          uuid primary key default gen_random_uuid(),
  session_id  uuid not null references chat_sessions(id) on delete cascade,
  role        text not null check (role in ('user', 'assistant')),
  content     text not null,
  created_at  timestamptz not null default now()
);

create index if not exists chat_messages_session_id_idx
  on chat_messages (session_id, created_at asc);

-- ── 3. journal_entries ───────────────────────────────────────
-- Auto-generated daily summaries + mood ratings.
create table if not exists journal_entries (
  id            uuid primary key default gen_random_uuid(),
  user_id       text not null,
  summary_text  text not null,
  current_mood  text not null check (
    current_mood in ('happy','sad','anxious','calm','mixed','angry','hopeful')
  ),
  mood_improved boolean not null default false,
  is_auto_saved boolean not null default true,
  created_at    timestamptz not null default now()
);

create index if not exists journal_entries_user_id_idx
  on journal_entries (user_id, created_at desc);

-- ── Row Level Security ───────────────────────────────────────
-- The backend uses the SERVICE-ROLE key which bypasses RLS.
-- Enable RLS so the anon key can never read other users' data.
alter table chat_sessions   enable row level security;
alter table chat_messages   enable row level security;
alter table journal_entries enable row level security;
