-- OpenDM core schema (squashed).
--
-- Single migration for a fresh self-hosted install: run this in your
-- Supabase project's SQL editor (or `supabase db push`) before first
-- sign-in. It creates the automation core tables, job queue, tenancy
-- (workspaces), RLS policies and RPCs the app expects.
--
-- Hosted-only tables (billing, affiliates, cross-posting, AI usage,
-- traffic-guard notifications) are intentionally not included.

-- ============================================================
-- 20260729000001_core_schema.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Core schema
--
-- profiles            → extends auth.users
-- instagram_accounts  → connected IG accounts (AES-256-GCM encrypted tokens)
-- automations         → AutoDM rules
-- dm_jobs             → audit log of every processed job
-- dm_sent_log         → deduplication (UNIQUE constraints are the guarantee)
-- automation_sessions → 2-step DM flow state (quick-reply button routing)
-- dm_logs             → per-session conversation history
-- debug_events        → live debug panel event stream
-- ═══════════════════════════════════════════════════════════════════════════

-- ── Shared trigger: auto-update updated_at ─────────────────────────────────
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;

-- ── profiles ───────────────────────────────────────────────────────────────
CREATE TABLE public.profiles (
  id          UUID        PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name   TEXT,
  avatar_url  TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TRIGGER profiles_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, avatar_url)
  VALUES (
    NEW.id,
    NEW.raw_user_meta_data->>'full_name',
    NEW.raw_user_meta_data->>'avatar_url'
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- Backfill: users created in the dashboard BEFORE this migration ran have no
-- profiles row (the trigger above didn't exist yet). No-op on fresh projects.
INSERT INTO public.profiles (id, full_name, avatar_url)
SELECT id, raw_user_meta_data->>'full_name', raw_user_meta_data->>'avatar_url'
FROM auth.users
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own profile"
  ON public.profiles FOR SELECT USING (auth.uid() = id);
CREATE POLICY "Users can update own profile"
  ON public.profiles FOR UPDATE USING (auth.uid() = id) WITH CHECK (auth.uid() = id);

-- ── instagram_accounts ─────────────────────────────────────────────────────
CREATE TABLE public.instagram_accounts (
  id                      UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id                 UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,

  instagram_user_id       TEXT        NOT NULL,  -- Meta IGSID of the business account
  username                TEXT        NOT NULL,
  name                    TEXT,
  profile_picture_url     TEXT,

  -- AES-256-GCM encrypted. Format: iv_hex:ciphertext_hex:authtag_hex. NEVER logged.
  access_token_encrypted  TEXT        NOT NULL,
  token_expires_at        TIMESTAMPTZ,

  is_active               BOOLEAN     NOT NULL DEFAULT true,

  -- Safety circuit breaker: when Meta returns a policy/spam block for this
  -- account, the engine pauses all sends until this timestamp.
  paused_until            TIMESTAMPTZ,
  pause_reason            TEXT,

  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX uq_instagram_accounts_igsid ON public.instagram_accounts(instagram_user_id);
CREATE INDEX idx_instagram_accounts_user_id ON public.instagram_accounts(user_id);
CREATE INDEX idx_instagram_accounts_is_active ON public.instagram_accounts(is_active) WHERE is_active = true;
CREATE INDEX idx_instagram_accounts_token_expiry ON public.instagram_accounts(token_expires_at) WHERE is_active = true;

CREATE TRIGGER instagram_accounts_updated_at
  BEFORE UPDATE ON public.instagram_accounts
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.instagram_accounts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own instagram accounts"
  ON public.instagram_accounts FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY "Users can delete own instagram accounts"
  ON public.instagram_accounts FOR DELETE USING (auth.uid() = user_id);

-- ── automations ────────────────────────────────────────────────────────────
CREATE TYPE public.automation_type AS ENUM ('comment_dm', 'dm_reply', 'story_reply');

CREATE TABLE public.automations (
  id                                  UUID            PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id                             UUID            NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  instagram_account_id                UUID            NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,

  name                                TEXT            NOT NULL,
  type                                automation_type NOT NULL,
  is_active                           BOOLEAN         NOT NULL DEFAULT true,

  -- Trigger: specific post (comment_dm) or NULL = all posts
  post_id                             TEXT,
  post_thumbnail_url                  TEXT,           -- UI snapshot, best-effort
  post_caption                        TEXT,           -- UI snapshot, best-effort

  -- NULL = any content triggers. ["*ANY*"] = explicit wildcard.
  -- Otherwise: case-insensitive whole-word match.
  keywords                            TEXT[],

  -- Public comment replies - one picked at random per trigger. Empty = none.
  comment_reply_options               TEXT[]          NOT NULL DEFAULT '{}',

  -- Opening DM
  dm_opening_message_enabled          BOOLEAN         NOT NULL DEFAULT true,
  dm_opening_message                  TEXT            NOT NULL DEFAULT '',
  dm_opening_message_button_title     TEXT,
  dm_opening_message_button_link      TEXT,

  -- Ask-to-follow gate (honor system - Meta has no follower-check endpoint)
  ask_to_follow_enabled               BOOLEAN         NOT NULL DEFAULT false,
  ask_to_follow_message               TEXT            NOT NULL DEFAULT 'Hey! It seems you''re not following me yet 😊',
  ask_to_follow_visit_profile_button  TEXT            NOT NULL DEFAULT 'Visit Profile',
  ask_to_follow_confirm_button        TEXT            NOT NULL DEFAULT 'I''m following ✅',

  -- Sequential responses after the quick-reply tap. JSONB array of DMResponse.
  dm_responses                        JSONB           NOT NULL DEFAULT '[]'::JSONB,

  total_dms_sent                      BIGINT          NOT NULL DEFAULT 0,

  created_at                          TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
  updated_at                          TIMESTAMPTZ     NOT NULL DEFAULT NOW()
);

ALTER TABLE public.automations
  ADD CONSTRAINT chk_dm_responses_is_array CHECK (jsonb_typeof(dm_responses) = 'array');

CREATE INDEX idx_automations_user_id ON public.automations(user_id);
CREATE INDEX idx_automations_active_account_type
  ON public.automations(instagram_account_id, type) WHERE is_active = true;

CREATE TRIGGER automations_updated_at
  BEFORE UPDATE ON public.automations
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.automations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own automations"
  ON public.automations FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY "Users can insert own automations"
  ON public.automations FOR INSERT WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users can update own automations"
  ON public.automations FOR UPDATE USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users can delete own automations"
  ON public.automations FOR DELETE USING (auth.uid() = user_id);

-- ── dm_jobs (audit log) ────────────────────────────────────────────────────
CREATE TYPE public.dm_job_status AS ENUM ('queued', 'processing', 'sent', 'failed', 'skipped');

CREATE TABLE public.dm_jobs (
  id                    UUID          PRIMARY KEY DEFAULT gen_random_uuid(),
  automation_id         UUID          NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID          NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,

  trigger_type          TEXT          NOT NULL CHECK (trigger_type IN ('comment', 'dm', 'story_reply', 'dm_reply_followup')),
  trigger_user_id       TEXT          NOT NULL,
  trigger_event_id      TEXT          NOT NULL,
  trigger_timestamp     TIMESTAMPTZ   NOT NULL,

  status                dm_job_status NOT NULL DEFAULT 'queued',
  error_message         TEXT,
  attempts              INTEGER       NOT NULL DEFAULT 0,
  sent_at               TIMESTAMPTZ,
  -- Idempotency for the public comment reply: a retried job must never post
  -- the visible reply a second time even when the DM leg is retried.
  public_reply_sent_at  TIMESTAMPTZ,

  created_at            TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

-- Required by the status-upsert (ON CONFLICT target)
CREATE UNIQUE INDEX uq_dm_jobs_automation_event ON public.dm_jobs(automation_id, trigger_event_id);
CREATE INDEX idx_dm_jobs_created_at ON public.dm_jobs(created_at DESC);

CREATE TRIGGER dm_jobs_updated_at
  BEFORE UPDATE ON public.dm_jobs
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.dm_jobs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own dm jobs"
  ON public.dm_jobs FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.automations a WHERE a.id = dm_jobs.automation_id AND a.user_id = auth.uid()));

-- ── dm_sent_log (deduplication - DB-level guarantee) ───────────────────────
CREATE TABLE public.dm_sent_log (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  trigger_user_id       TEXT        NOT NULL,
  trigger_event_id      TEXT        NOT NULL,
  sent_at               TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- One DM per trigger event per automation. Non-negotiable.
CREATE UNIQUE INDEX uq_dm_sent_log_automation_event ON public.dm_sent_log(automation_id, trigger_event_id);
-- One DM per person per automation (even across multiple comments).
CREATE UNIQUE INDEX uq_dm_sent_log_automation_user ON public.dm_sent_log(automation_id, trigger_user_id);
CREATE INDEX idx_dm_sent_log_sent_at ON public.dm_sent_log(sent_at DESC);

ALTER TABLE public.dm_sent_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own dm sent log"
  ON public.dm_sent_log FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.automations a WHERE a.id = dm_sent_log.automation_id AND a.user_id = auth.uid()));

-- ── automation_sessions (2-step quick-reply flow) ──────────────────────────
CREATE TABLE public.automation_sessions (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  audience_ig_user_id   TEXT        NOT NULL,
  current_step          INTEGER     NOT NULL DEFAULT 1,
  completed             BOOLEAN     NOT NULL DEFAULT FALSE,
  expires_at            TIMESTAMPTZ NOT NULL,
  started_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_activity_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- One active session per (automation, audience member).
CREATE UNIQUE INDEX automation_sessions_active_unique
  ON public.automation_sessions (automation_id, audience_ig_user_id) WHERE completed = FALSE;
CREATE INDEX automation_sessions_lookup_idx
  ON public.automation_sessions (instagram_account_id, audience_ig_user_id, completed, expires_at);

ALTER TABLE public.automation_sessions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own automation sessions"
  ON public.automation_sessions FOR SELECT
  USING (automation_id IN (SELECT id FROM public.automations WHERE user_id = auth.uid()));

-- ── dm_logs (conversation history) ─────────────────────────────────────────
CREATE TABLE public.dm_logs (
  id           UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id   UUID        NOT NULL REFERENCES public.automation_sessions(id) ON DELETE CASCADE,
  direction    TEXT        NOT NULL CHECK (direction IN ('inbound', 'outbound')),
  step         INTEGER,
  message_text TEXT        NOT NULL,
  sent_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX dm_logs_session_idx ON public.dm_logs (session_id, sent_at);

ALTER TABLE public.dm_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own dm logs"
  ON public.dm_logs FOR SELECT
  USING (session_id IN (
    SELECT s.id FROM public.automation_sessions s
    JOIN public.automations a ON a.id = s.automation_id
    WHERE a.user_id = auth.uid()
  ));

-- ── debug_events (live debug panel) ────────────────────────────────────────
CREATE TABLE public.debug_events (
  id           UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
  service      TEXT         NOT NULL,                  -- 'webhook' | 'worker' | 'instagram'
  level        TEXT         NOT NULL DEFAULT 'info',   -- 'info' | 'warn' | 'error'
  event_type   TEXT         NOT NULL,
  status       TEXT         NOT NULL DEFAULT 'ok',     -- 'ok' | 'error' | 'skipped' | 'processing'
  message      TEXT         NOT NULL,
  metadata     JSONB        NOT NULL DEFAULT '{}'::jsonb
);

CREATE INDEX debug_events_created_at_idx ON public.debug_events (created_at DESC);

-- No user policies: service-role only (read surfaced via API in debug mode).
ALTER TABLE public.debug_events ENABLE ROW LEVEL SECURITY;

-- ── RPC: atomic DM counter ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.increment_automation_dms_sent(automation_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.automations SET total_dms_sent = total_dms_sent + 1 WHERE id = automation_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_automation_dms_sent(UUID) TO service_role;

-- ── Storage bucket for card DM images (public: Meta must fetch the URLs) ───
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('card-images', 'card-images', true, 2097152, ARRAY['image/jpeg', 'image/jpg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO NOTHING;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'Auth users upload card images') THEN
    CREATE POLICY "Auth users upload card images"
      ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'card-images');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'Public read card images') THEN
    CREATE POLICY "Public read card images"
      ON storage.objects FOR SELECT TO public USING (bucket_id = 'card-images');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'Auth users delete card images') THEN
    CREATE POLICY "Auth users delete card images"
      ON storage.objects FOR DELETE TO authenticated USING (bucket_id = 'card-images');
  END IF;
END $$;

-- ============================================================
-- 20260729000002_app_settings.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - App settings (single-row table)
--
-- Holds the self-hoster's Meta app credentials, entered through the in-app
-- Setup Wizard. The App Secret is AES-256-GCM encrypted with the deployment's
-- TOKEN_ENCRYPTION_KEY before it is stored - never plaintext in the DB.
--
-- No RLS user policies: this table is service-role only. All reads/writes go
-- through authenticated API routes which mask/decrypt as appropriate.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE public.app_settings (
  -- Single-row table: id is always 1
  id                          INTEGER     PRIMARY KEY CHECK (id = 1),

  meta_app_id                 TEXT,
  meta_app_secret_encrypted   TEXT,       -- AES-256-GCM: iv:ciphertext:authtag
  -- Optional. Meta signs webhooks with the Instagram app secret for
  -- Instagram-Login apps but the Facebook app secret for Facebook-Login apps.
  -- Storing both lets signature verification accept either - kills a whole
  -- class of "webhook silently rejected" setup failures.
  meta_fb_app_secret_encrypted TEXT,      -- AES-256-GCM: iv:ciphertext:authtag
  webhook_verify_token        TEXT,       -- generated by the setup wizard

  setup_completed             BOOLEAN     NOT NULL DEFAULT false,

  created_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TRIGGER app_settings_updated_at
  BEFORE UPDATE ON public.app_settings
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;

-- Seed the singleton row so the app can always UPDATE id=1
INSERT INTO public.app_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

-- ============================================================
-- 20260729000003_job_queue_and_rate_limiter.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Postgres-native job queue + sliding-window rate limiter
--
-- Replaces BullMQ + Redis from the original two-service architecture.
-- Serverless-safe: jobs are claimed with FOR UPDATE SKIP LOCKED so any number
-- of concurrent function invocations can drain the queue without double-sends.
--
-- job_queue      → pending/delayed AutoDM work (overflow, retries, follow-ups)
-- dm_rate_events → one row per DM sent, used for the 180/hour rolling window
-- ═══════════════════════════════════════════════════════════════════════════

-- ── job_queue ──────────────────────────────────────────────────────────────
CREATE TABLE public.job_queue (
  id           UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  job_type     TEXT        NOT NULL CHECK (job_type IN ('auto_dm', 'follow_up')),
  payload      JSONB       NOT NULL,
  -- Idempotency: Meta retries webhooks - same event never creates two jobs.
  dedupe_key   TEXT        NOT NULL UNIQUE,
  status       TEXT        NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'done', 'failed')),
  run_after    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  attempts     INTEGER     NOT NULL DEFAULT 0,
  max_attempts INTEGER     NOT NULL DEFAULT 3,
  last_error   TEXT,
  locked_at    TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_job_queue_due ON public.job_queue (run_after) WHERE status = 'pending';
CREATE INDEX idx_job_queue_created_at ON public.job_queue (created_at DESC);

CREATE TRIGGER job_queue_updated_at
  BEFORE UPDATE ON public.job_queue
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- Service-role only
ALTER TABLE public.job_queue ENABLE ROW LEVEL SECURITY;

-- ── RPC: claim due jobs (concurrency-safe) ─────────────────────────────────
-- Atomically claims up to p_limit due jobs. Also self-heals: 'processing'
-- jobs whose invocation died (locked > 10 minutes ago) are reclaimed.
CREATE OR REPLACE FUNCTION public.claim_due_jobs(p_limit INTEGER DEFAULT 10)
RETURNS SETOF public.job_queue
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- Reclaim jobs stuck in 'processing' (crashed/timed-out invocations)
  UPDATE public.job_queue
  SET status = 'pending', locked_at = NULL
  WHERE status = 'processing' AND locked_at < NOW() - INTERVAL '10 minutes';

  RETURN QUERY
  UPDATE public.job_queue jq
  SET status = 'processing', locked_at = NOW()
  WHERE jq.id IN (
    SELECT id FROM public.job_queue
    WHERE status = 'pending' AND run_after <= NOW()
    ORDER BY run_after ASC
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  )
  RETURNING jq.*;
END;
$$;

GRANT EXECUTE ON FUNCTION public.claim_due_jobs(INTEGER) TO service_role;

-- ── dm_rate_events + atomic rate-limit check ───────────────────────────────
CREATE TABLE public.dm_rate_events (
  id                    BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  sent_at               TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_dm_rate_events_window ON public.dm_rate_events (instagram_account_id, sent_at DESC);

ALTER TABLE public.dm_rate_events ENABLE ROW LEVEL SECURITY;

-- Checks the rolling 60-minute window for an account. If under the limit,
-- records the send and returns allowed=true. Runs in a single transaction with
-- a per-account advisory lock, so concurrent invocations can never overshoot.
--
-- Default limit 180/hour: Meta's hard limit is 200 - the 20-DM buffer covers
-- manual DMs the creator sends themselves.
CREATE OR REPLACE FUNCTION public.check_and_record_dm_rate_limit(
  p_account_id UUID,
  p_limit      INTEGER DEFAULT 180
)
RETURNS TABLE (allowed BOOLEAN, current_count INTEGER, retry_after_seconds INTEGER)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_count  INTEGER;
  v_oldest TIMESTAMPTZ;
BEGIN
  -- Serialize concurrent checks for the same account within this transaction
  PERFORM pg_advisory_xact_lock(hashtext(p_account_id::text));

  -- Opportunistic cleanup of expired window entries for this account
  DELETE FROM public.dm_rate_events
  WHERE instagram_account_id = p_account_id AND sent_at < NOW() - INTERVAL '1 hour';

  SELECT COUNT(*) INTO v_count
  FROM public.dm_rate_events
  WHERE instagram_account_id = p_account_id AND sent_at > NOW() - INTERVAL '1 hour';

  IF v_count >= p_limit THEN
    SELECT MIN(sent_at) INTO v_oldest
    FROM public.dm_rate_events
    WHERE instagram_account_id = p_account_id AND sent_at > NOW() - INTERVAL '1 hour';

    RETURN QUERY SELECT
      false,
      v_count,
      GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_oldest + INTERVAL '1 hour' - NOW())))::INTEGER + 1);
    RETURN;
  END IF;

  INSERT INTO public.dm_rate_events (instagram_account_id) VALUES (p_account_id);

  RETURN QUERY SELECT true, v_count + 1, 0;
END;
$$;

GRANT EXECUTE ON FUNCTION public.check_and_record_dm_rate_limit(UUID, INTEGER) TO service_role;

-- ── RPC: housekeeping (called by the cron endpoint) ────────────────────────
CREATE OR REPLACE FUNCTION public.cleanup_old_rows()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.debug_events WHERE created_at < NOW() - INTERVAL '7 days';
  DELETE FROM public.job_queue WHERE status IN ('done', 'failed') AND updated_at < NOW() - INTERVAL '7 days';
  DELETE FROM public.dm_rate_events WHERE sent_at < NOW() - INTERVAL '2 hours';
  DELETE FROM public.automation_sessions WHERE completed = TRUE AND last_activity_at < NOW() - INTERVAL '30 days';
END;
$$;

GRANT EXECUTE ON FUNCTION public.cleanup_old_rows() TO service_role;

-- ============================================================
-- 20260730000001_contacts.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Contacts (automation-captured audience CRM)
--
-- A contact is every unique audience member captured through an automation
-- interaction: commented a trigger, DM'd a keyword, story-replied, or tapped
-- a flow button. Rows are written by the engine (service role) as events flow;
-- usernames + follow status are enriched from Instagram's User Profile API
-- (available for anyone who has messaged the account).
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE public.contacts (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  audience_ig_user_id   TEXT        NOT NULL,   -- IGSID of the audience member

  username              TEXT,                   -- enriched: comments carry it; DMs via profile API
  follows_business      BOOLEAN,                -- last known follow status (null = never checked)

  first_interaction_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_interaction_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_trigger_type     TEXT,                   -- 'comment' | 'dm' | 'story_reply' | 'button'
  last_automation_id    UUID        REFERENCES public.automations(id) ON DELETE SET NULL,
  total_triggers        INTEGER     NOT NULL DEFAULT 1,

  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX uq_contacts_account_audience
  ON public.contacts (instagram_account_id, audience_ig_user_id);
CREATE INDEX idx_contacts_last_interaction
  ON public.contacts (instagram_account_id, last_interaction_at DESC);

CREATE TRIGGER contacts_updated_at
  BEFORE UPDATE ON public.contacts
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.contacts ENABLE ROW LEVEL SECURITY;

-- Users see contacts captured by their own connected accounts. Writes are
-- service-role only (the engine).
CREATE POLICY "Users can view own contacts"
  ON public.contacts FOR SELECT
  USING (
    instagram_account_id IN (
      SELECT id FROM public.instagram_accounts WHERE user_id = auth.uid()
    )
  );

-- ── RPC: record an interaction (atomic upsert + counter) ───────────────────
CREATE OR REPLACE FUNCTION public.record_contact_interaction(
  p_account_id    UUID,
  p_audience_id   TEXT,
  p_username      TEXT,
  p_trigger_type  TEXT,
  p_automation_id UUID
)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.contacts (
    instagram_account_id, audience_ig_user_id, username,
    last_trigger_type, last_automation_id
  )
  VALUES (p_account_id, p_audience_id, NULLIF(TRIM(p_username), ''), p_trigger_type, p_automation_id)
  ON CONFLICT (instagram_account_id, audience_ig_user_id) DO UPDATE SET
    last_interaction_at = NOW(),
    last_trigger_type   = EXCLUDED.last_trigger_type,
    last_automation_id  = COALESCE(EXCLUDED.last_automation_id, contacts.last_automation_id),
    username            = COALESCE(EXCLUDED.username, contacts.username),
    total_triggers      = contacts.total_triggers + 1;
END;
$$;

GRANT EXECUTE ON FUNCTION public.record_contact_interaction(UUID, TEXT, TEXT, TEXT, UUID) TO service_role;

-- ── RPC: enrich profile fields (username / follow status) ──────────────────
CREATE OR REPLACE FUNCTION public.update_contact_profile(
  p_account_id  UUID,
  p_audience_id TEXT,
  p_username    TEXT,
  p_follows     BOOLEAN
)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.contacts SET
    username         = COALESCE(NULLIF(TRIM(p_username), ''), username),
    follows_business = COALESCE(p_follows, follows_business)
  WHERE instagram_account_id = p_account_id AND audience_ig_user_id = p_audience_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_contact_profile(UUID, TEXT, TEXT, BOOLEAN) TO service_role;

-- ============================================================
-- 20260730000002_data_deletion_requests.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Meta data deletion requests
--
-- Durable record of every Meta data-deletion callback (POST
-- /api/meta/data-deletion). Meta requires the callback to initiate deletion
-- and return a public status URL + alphanumeric confirmation code; this
-- table is what the status endpoint/page reads.
--
-- meta_user_id is the app-scoped ID from the signed_request payload: for
-- Instagram Login that is the IG-scoped ID returned as `id` by the IG /me
-- endpoint at connect time - the same value stored in
-- instagram_accounts.instagram_user_id for connected accounts, and in the
-- audience columns (contacts.audience_ig_user_id etc.) for audience members.
--
-- Written and read ONLY by the service role (the callbacks are
-- unauthenticated by design; authenticity comes from the signed_request
-- HMAC). RLS is enabled with NO policies, exactly like job_queue.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE public.data_deletion_requests (
  id                UUID        PRIMARY KEY DEFAULT gen_random_uuid(),

  -- App-scoped Meta/IG user ID from the verified signed_request.
  meta_user_id      TEXT        NOT NULL,

  -- Alphanumeric code returned to Meta and shown to the user; the sole
  -- lookup key for the public status endpoint (bearer knowledge by design).
  confirmation_code TEXT        NOT NULL UNIQUE,

  -- received → processing → completed | not_found | failed
  --   completed : matching data was found and deleted
  --   not_found : request processed, no data existed for this ID
  --   failed    : processing errored; safe to re-drive (deletion is idempotent)
  status            TEXT        NOT NULL DEFAULT 'received'
                    CHECK (status IN ('received', 'processing', 'completed', 'failed', 'not_found')),

  -- Set when the ID matched a connected account. SET NULL (never CASCADE):
  -- processing a request deletes that account row, and the deletion record
  -- itself must survive as the audit trail.
  account_id        UUID        REFERENCES public.instagram_accounts(id) ON DELETE SET NULL,
  operator_user_id  UUID        REFERENCES public.profiles(id) ON DELETE SET NULL,

  -- Sanitised processing error (never contains secrets or tokens).
  error             TEXT,

  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at      TIMESTAMPTZ
);

CREATE INDEX idx_data_deletion_requests_meta_user
  ON public.data_deletion_requests (meta_user_id, created_at DESC);

CREATE TRIGGER data_deletion_requests_updated_at
  BEFORE UPDATE ON public.data_deletion_requests
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- Service-role only: no user policies.
ALTER TABLE public.data_deletion_requests ENABLE ROW LEVEL SECURITY;

-- ============================================================
-- 20260730000003_debug_events_user_id.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Per-user ownership for debug_events
--
-- debug_events was instance-global: it had no user column, GET
-- /api/debug/events returned the newest 200 events to ANY authenticated
-- user (metadata can contain other operators' account IDs, usernames and
-- error detail), and DELETE wiped the whole instance log (security audit
-- finding #6). This migration adds the ownership column the API now scopes
-- on:
--
--   * src/lib/debugLog.ts persists user_id whenever the caller context has
--     one (metadata.userId - e.g. the OAuth callback, webhook/job processing
--     for a known account, cron token refresh).
--   * GET returns only rows where user_id = the authenticated user; rows
--     with user_id NULL (system events with no derivable owner, e.g.
--     pre-auth webhook verification) are hidden from ordinary users.
--   * DELETE removes only the caller's own rows.
--
-- user_id is deliberately a plain UUID with NO foreign key: this is a log
-- table - a logging write must never fail because of an FK, and events must
-- survive operator-account removal (they age out via cleanup_old_rows(),
-- 7 days). Existing rows stay NULL and are therefore hidden by the new API
-- scoping, which is the intended privacy-preserving default.
--
-- RLS posture is unchanged: RLS stays enabled with NO user policies, so the
-- table remains service-role only and ownership is enforced in the API
-- layer, exactly like the rest of the service-role data path.
--
-- FILE ONLY - not applied to any database by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TABLE public.debug_events
  ADD COLUMN user_id UUID;

COMMENT ON COLUMN public.debug_events.user_id IS
  'Owning operator (Supabase auth user id) when derivable at log time; NULL for system events with no user context. API reads/deletes are scoped to this column.';

-- Supports the panel query: newest events for one user.
CREATE INDEX debug_events_user_created_idx
  ON public.debug_events (user_id, created_at DESC);

-- ============================================================
-- 20260730000004_keyword_trigger_config.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 1) — trigger_config for keyword hardening (row 8).
--
-- Adapted from release-prep 20260731000009_flow_graph_and_reel_trigger.sql,
-- reviewed individually. ONLY the trigger_config column is ported: the
-- webhook reads trigger_config.excluded_keywords from it, and the hardened
-- keyword matcher's explicit-wildcard check reads trigger_mode /
-- keywords_any_mode from it.
--
-- DELIBERATELY NOT PORTED from …000009: the flow_graph column and the
-- 'reel_dm' automation_type enum value — the flow-graph engine (row 19) is
-- out of scope for this workstream.
--
-- Production already has this column (RP …000009); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS trigger_config JSONB DEFAULT '{}'::JSONB;

COMMENT ON COLUMN public.automations.trigger_config IS
  'Extended trigger parameters (excluded_keywords, trigger_mode/keywords_any_mode explicit-wildcard opt-in)';

-- ============================================================
-- 20260730000005_public_reply_gate.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 1) — Public reply gate columns (row 6).
--
-- Adapted from release-prep 20260731000005_public_replies_and_ai.sql,
-- reviewed individually. ONLY the two non-AI columns the restored gate
-- needs are ported:
--   public_reply_enabled  — the ON/OFF gate the engine now honours
--   public_reply_options  — preferred reply pool (falls back to
--                           comment_reply_options in the engine)
--
-- DELIBERATELY NOT PORTED from …000005 (AI / reservation scope):
--   public_reply_mode, public_reply_ai_instructions, ai_runtime_*,
--   ai_model, dm_opening_message_variations, removed_hosted_table, and the
--   comment_public_reply_reservations table + RPCs (row 13 was classified
--   REPLACED BY DIFFERENT IMPLEMENTATION — the candidate's dedupe design
--   stays). AI features are a separate pending owner decision.
--
-- Production already has these columns (RP …000005); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS public_reply_enabled BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS public_reply_options TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[];

-- Backfill the preferred pool from the legacy pool where one exists
-- (same backfill release-prep performed).
UPDATE public.automations
SET public_reply_options = comment_reply_options
WHERE pg_catalog.array_length(comment_reply_options, 1) > 0
  AND (pg_catalog.array_length(public_reply_options, 1) IS NULL
       OR pg_catalog.array_length(public_reply_options, 1) = 0);

-- ============================================================
-- 20260730000006_recipient_opt_outs.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 1) — Recipient opt-out suppression, adapted from
-- release-prep 20260731000008_opt_out_suppression.sql (reviewed file-by-file).
-- Table/RPC names are IDENTICAL to production (which already has them); this
-- file exists for fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Recipient Opt-Out & Suppression Migration
--
-- Provides persistent, recipient-level opt-out suppression to honor user intent
-- (e.g. STOP, UNSUBSCRIBE, DON'T DM ME) and Meta platform policies.
--
-- Guarantees:
-- 1. Recipient opt-out state is persisted per connected Instagram account.
-- 2. Once opted out, an audience member can never be sent an automated DM,
--    follow-up, or public reply from that account.
-- 3. Duplicate opt-out events are handled idempotently via uq_recipient_opt_out.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.recipient_opt_outs (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  recipient_id          TEXT        NOT NULL,
  trigger_event_id      TEXT,
  opt_out_text          TEXT,
  reason                TEXT        NOT NULL DEFAULT 'keyword',
  created_at            TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT uq_recipient_opt_out UNIQUE (instagram_account_id, recipient_id)
);

CREATE INDEX IF NOT EXISTS idx_recipient_opt_outs_lookup 
  ON public.recipient_opt_outs(instagram_account_id, recipient_id);

ALTER TABLE public.recipient_opt_outs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own recipient opt outs" ON public.recipient_opt_outs;
CREATE POLICY "Users can view own recipient opt outs"
  ON public.recipient_opt_outs FOR SELECT
  TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.instagram_accounts a
    WHERE a.id = recipient_opt_outs.instagram_account_id AND a.user_id = auth.uid()
  ));

GRANT USAGE ON SCHEMA public TO authenticated;
GRANT SELECT ON public.instagram_accounts TO authenticated;
REVOKE ALL ON TABLE public.recipient_opt_outs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.recipient_opt_outs TO authenticated;
GRANT ALL ON TABLE public.recipient_opt_outs TO service_role;

-- ── 1: Atomic Opt-Out Record RPC ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.record_recipient_opt_out(
  p_instagram_account_id UUID,
  p_recipient_id TEXT,
  p_trigger_event_id TEXT DEFAULT NULL,
  p_opt_out_text TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT 'keyword'
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.recipient_opt_outs (
    instagram_account_id,
    recipient_id,
    trigger_event_id,
    opt_out_text,
    reason,
    created_at
  )
  VALUES (
    p_instagram_account_id,
    p_recipient_id,
    p_trigger_event_id,
    p_opt_out_text,
    p_reason,
    pg_catalog.now()
  )
  ON CONFLICT (instagram_account_id, recipient_id) DO UPDATE
  SET
    trigger_event_id = COALESCE(EXCLUDED.trigger_event_id, public.recipient_opt_outs.trigger_event_id),
    opt_out_text = COALESCE(EXCLUDED.opt_out_text, public.recipient_opt_outs.opt_out_text),
    reason = EXCLUDED.reason;

  RETURN true;
END;
$$;

-- ── 2: Suppression Check RPC ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.is_recipient_suppressed(
  p_instagram_account_id UUID,
  p_recipient_id TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.recipient_opt_outs
    WHERE instagram_account_id = p_instagram_account_id
      AND recipient_id = p_recipient_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.record_recipient_opt_out(UUID, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_recipient_opt_out(UUID, TEXT, TEXT, TEXT, TEXT) TO service_role;

REVOKE ALL ON FUNCTION public.is_recipient_suppressed(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_recipient_suppressed(UUID, TEXT) TO service_role;

-- ============================================================
-- 20260730000008_follow_up_messages.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 1) — Scheduled follow-up messages, adapted from
-- release-prep 20260731000007_follow_up_messages.sql (reviewed file-by-file).
-- DELIBERATE DEVIATION: follow_up_ai_instructions is NOT created — AI
-- generation is a separate pending owner decision; follow-ups send their
-- stored message text only. Production already has the RP table/columns;
-- this file exists for fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ══════════════════════════════════════════════════════════════════════════════
-- Migration: 20260731000007_follow_up_messages.sql
--
-- Follow-up Message Builder & Compliance Infrastructure:
--  1. Add follow-up configuration columns to public.automations:
--     - follow_up_enabled: boolean default false
--     - follow_up_delay_minutes: integer default 60 (10, 20, 60, 120)
--     - follow_up_message: text default ''
--  2. Create public.automation_follow_ups tracking table:
--     - Durable tracking of scheduled follow-ups with states:
--       'waiting_response', 'scheduled', 'sending', 'sent', 'skipped', 'expired', 'held', 'failed'
--     - Enforces Meta policy: comment triggers start in 'waiting_response'; only a verified inbound response promotes to 'scheduled'.
--     - Idempotency: UNIQUE (automation_id, recipient_id, qualified_event_id)
--  3. Row Level Security and indexes for high-throughput concurrency.
-- ══════════════════════════════════════════════════════════════════════════════

-- ── 1. Automations follow-up columns ──────────────────────────────────────────
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS follow_up_enabled BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS follow_up_delay_minutes INTEGER NOT NULL DEFAULT 60
    CHECK (follow_up_delay_minutes IN (10, 20, 60, 120)),
  ADD COLUMN IF NOT EXISTS follow_up_message TEXT NOT NULL DEFAULT '';

-- ── 2. automation_follow_ups tracking table ────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.automation_follow_ups (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  session_id            UUID        REFERENCES public.automation_sessions(id) ON DELETE SET NULL,
  recipient_id          TEXT        NOT NULL,
  recipient_username    TEXT,
  qualified_event_id    TEXT        NOT NULL,
  qualified_timestamp   TIMESTAMPTZ NOT NULL,
  scheduled_for         TIMESTAMPTZ NOT NULL,
  status                TEXT        NOT NULL DEFAULT 'scheduled'
                                    CHECK (status IN ('waiting_response', 'scheduled', 'sending', 'sent', 'skipped', 'expired', 'held', 'failed')),
  message_snapshot      TEXT        NOT NULL DEFAULT '',
  error_reason          TEXT,
  sent_at               TIMESTAMPTZ,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_follow_up_schedule UNIQUE (automation_id, recipient_id, qualified_event_id)
);

CREATE INDEX IF NOT EXISTS idx_follow_ups_account_status
  ON public.automation_follow_ups (instagram_account_id, status);

CREATE INDEX IF NOT EXISTS idx_follow_ups_automation_status
  ON public.automation_follow_ups (automation_id, status);

CREATE INDEX IF NOT EXISTS idx_follow_ups_scheduled_for
  ON public.automation_follow_ups (scheduled_for) WHERE status = 'scheduled';

ALTER TABLE public.automation_follow_ups ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own follow ups" ON public.automation_follow_ups;
CREATE POLICY "Users can view own follow ups"
  ON public.automation_follow_ups FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.automations a WHERE a.id = automation_follow_ups.automation_id AND a.user_id = auth.uid()));

GRANT ALL ON TABLE public.automation_follow_ups TO service_role;
GRANT SELECT ON TABLE public.automation_follow_ups TO authenticated;

-- ============================================================
-- 20260730000009_flow_graph_and_reel_trigger.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — Flow graph + Reel trigger (row 19).
--
-- Adapted from release-prep 20260731000009_flow_graph_and_reel_trigger.sql,
-- reviewed individually. The trigger_config column from that migration was
-- already ported by the safety workstream (candidate …000004), so only the
-- two remaining pieces are added here:
--   1. the 'reel_dm' value on the automation_type enum (shared-Reel DM
--      trigger), and
--   2. the automations.flow_graph JSONB column (canonical visual flow
--      builder graph executed by src/lib/automation/flowEngine.ts).
--
-- Production already has both (RP …000009); this file exists for
-- fresh-install parity and is idempotent-safe (IF NOT EXISTS throughout;
-- the enum ADD VALUE is a no-op when the value is already present).
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- 1. Forward-only enum extension for incoming shared-Reel DM trigger
ALTER TYPE public.automation_type ADD VALUE IF NOT EXISTS 'reel_dm';

-- 2. Add canonical flow_graph JSONB column to automations table
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS flow_graph JSONB DEFAULT NULL;

COMMENT ON COLUMN public.automations.flow_graph IS 'Canonical visual flow builder graph (nodes, edges, positions, version)';

-- ============================================================
-- 20260730000010_security_hardening.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20260731000001_security_hardening.sql, reviewed individually.
-- Schema port only (app_settings.owner_user_id + index, storage delete
-- policy tightening). The candidate setup route's env-based owner guard
-- (src/lib/owner.ts, row 25) is deliberately UNCHANGED — nothing in the
-- candidate reads this column yet; it exists so the production-recorded
-- owner value has a home in a fresh install and a future DB-backed guard
-- can adopt it without a schema change.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Security Hardening & Owner Scoping Migration
--
-- 1. app_settings: Record installation owner (owner_user_id) to prevent
--    unauthorized non-owner users from overwriting global Meta credentials.
-- 2. storage.objects: Restrict card image deletion to the uploading owner.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── 1. Installation Owner on app_settings ──────────────────────────────────
ALTER TABLE public.app_settings
  ADD COLUMN IF NOT EXISTS owner_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_app_settings_owner_user_id ON public.app_settings(owner_user_id);

-- If there is already an existing user in auth.users and app_settings is completed,
-- default owner_user_id to the oldest profile/user to preserve existing setup.
UPDATE public.app_settings
SET owner_user_id = (SELECT id FROM public.profiles ORDER BY created_at ASC LIMIT 1)
WHERE id = 1 AND owner_user_id IS NULL AND setup_completed = true;

-- ── 2. Storage Image Deletion Policy Fix ───────────────────────────────────
-- Drop the overly permissive deletion policy that allowed any authenticated user
-- to delete any card image.
DROP POLICY IF EXISTS "Auth users delete card images" ON storage.objects;
DROP POLICY IF EXISTS "Auth users delete own card images" ON storage.objects;

-- Re-create with strict ownership check (user can only delete their own uploads).
-- Supabase Storage schemas use 'owner' (UUID) or 'owner_id' (text). Dynamically
-- adapt to the column present on this database to guarantee idempotent execution.
DO $$
DECLARE
  has_owner_id BOOLEAN;
  has_owner BOOLEAN;
  using_clause TEXT;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_schema = 'storage' AND table_name = 'objects' AND column_name = 'owner_id'
  ) INTO has_owner_id;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_schema = 'storage' AND table_name = 'objects' AND column_name = 'owner'
  ) INTO has_owner;

  IF has_owner_id AND has_owner THEN
    using_clause := 'bucket_id = ''card-images'' AND (owner = auth.uid() OR owner_id = (SELECT auth.uid()::text))';
  ELSIF has_owner_id THEN
    using_clause := 'bucket_id = ''card-images'' AND (owner_id = (SELECT auth.uid()::text))';
  ELSE
    using_clause := 'bucket_id = ''card-images'' AND (owner = auth.uid())';
  END IF;

  EXECUTE format(
    'CREATE POLICY "Auth users delete own card images" ON storage.objects FOR DELETE TO authenticated USING (%s)',
    using_clause
  );
END $$;


-- ============================================================
-- 20260730000011_queue_claim_limit_fix.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20260731000002_queue_claim_limit_fix.sql, reviewed individually.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Queue Claim Limit & Concurrency Fix
--
-- Replaces claim_due_jobs() with a CTE-materialized FOR UPDATE SKIP LOCKED.
-- In the original subquery-based implementation (WHERE jq.id IN (SELECT ... LIMIT n FOR UPDATE SKIP LOCKED)),
-- PostgreSQL's query engine re-evaluated the subquery per candidate row in jq.
-- Because previous rows were skipped due to SKIP LOCKED, subsequent rows were selected,
-- resulting in unconstrained batch claims exceeding p_limit.
--
-- The CTE (WITH targets AS (...) UPDATE jq FROM targets) materializes the exact
-- p_limit row IDs once, guaranteeing strict batch boundaries under all conditions.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.claim_due_jobs(p_limit INTEGER DEFAULT 10)
RETURNS SETOF public.job_queue
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- Reclaim jobs stuck in 'processing' (crashed/timed-out invocations)
  UPDATE public.job_queue
  SET status = 'pending', locked_at = NULL
  WHERE status = 'processing' AND locked_at < NOW() - INTERVAL '10 minutes';

  RETURN QUERY
  WITH targets AS (
    SELECT id FROM public.job_queue
    WHERE status = 'pending' AND run_after <= NOW()
    ORDER BY run_after ASC
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  )
  UPDATE public.job_queue jq
  SET status = 'processing', locked_at = NOW()
  FROM targets
  WHERE jq.id = targets.id
  RETURNING jq.*;
END;
$$;

GRANT EXECUTE ON FUNCTION public.claim_due_jobs(INTEGER) TO service_role;

-- ============================================================
-- 20260730000012_rate_limit_conservative_default.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20260731000003_rate_limit_conservative_default.sql, reviewed individually.
-- Changes only the RPC's DEFAULT limit (180 -> 100). The candidate engine
-- always passes its 180 cap explicitly (processJob DM_LIMIT_PER_HOUR), so
-- runtime behaviour is unchanged; this matches production for any caller
-- that relies on the default.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Conservative Rate Limit Default Migration (100 DMs/hour)
--
-- Updates the default rate limit parameter in check_and_record_dm_rate_limit
-- from 180 down to 100 DMs/hour to provide a conservative 50% safety cushion
-- against Meta policy blocks (Error 368 / 613).
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.check_and_record_dm_rate_limit(
  p_account_id UUID,
  p_limit      INTEGER DEFAULT 100
)
RETURNS TABLE (
  allowed              BOOLEAN,
  current_count        INTEGER,
  retry_after_seconds  INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
  v_oldest_event TIMESTAMPTZ;
  v_retry_after INTEGER := 0;
BEGIN
  -- Advisory lock serialized per account
  PERFORM pg_advisory_xact_lock(hashtext(p_account_id::text));

  -- Opportunistic cleanup of expired window entries (> 1 hour old)
  DELETE FROM public.dm_rate_events
  WHERE instagram_account_id = p_account_id
    AND sent_at < NOW() - INTERVAL '1 hour';

  -- Count sends within current 1-hour window
  SELECT count(*), min(sent_at)
  INTO v_count, v_oldest_event
  FROM public.dm_rate_events
  WHERE instagram_account_id = p_account_id
    AND sent_at > NOW() - INTERVAL '1 hour';

  IF v_count >= p_limit THEN
    v_retry_after := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_oldest_event + INTERVAL '1 hour' - NOW())))::INTEGER + 1);
    RETURN QUERY SELECT false, v_count, v_retry_after;
    RETURN;
  END IF;

  -- Record send
  INSERT INTO public.dm_rate_events (instagram_account_id)
  VALUES (p_account_id);

  RETURN QUERY SELECT true, v_count + 1, 0;
END;
$$;

GRANT EXECUTE ON FUNCTION public.check_and_record_dm_rate_limit(UUID, INTEGER) TO service_role;

-- ============================================================
-- 20260730000013_restrict_service_role_rpcs.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028121508_restrict_service_role_rpcs.sql, reviewed individually.
-- Every function named here exists in the candidate migration set
-- (core schema, job queue, contacts) — verified before porting.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- Restrict service-side SECURITY DEFINER RPCs to the backend service role.
--
-- These functions are only called by server-side code using createServiceClient().
-- Earlier migrations granted service_role but did not revoke PostgreSQL's default
-- PUBLIC EXECUTE privilege, which also made them callable by anon/authenticated.
-- Keep owner-scoped Traffic Guard RPCs unchanged; their access is handled separately.

REVOKE ALL ON FUNCTION public.check_and_record_dm_rate_limit(UUID, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_and_record_dm_rate_limit(UUID, INTEGER) TO service_role;

REVOKE ALL ON FUNCTION public.claim_due_jobs(INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_due_jobs(INTEGER) TO service_role;

REVOKE ALL ON FUNCTION public.cleanup_old_rows() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_old_rows() TO service_role;

REVOKE ALL ON FUNCTION public.increment_automation_dms_sent(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.increment_automation_dms_sent(UUID) TO service_role;

REVOKE ALL ON FUNCTION public.record_contact_interaction(UUID, TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_contact_interaction(UUID, TEXT, TEXT, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.update_contact_profile(UUID, TEXT, TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_contact_profile(UUID, TEXT, TEXT, BOOLEAN) TO service_role;

-- Trigger-only helper: cannot be invoked through PostgREST as a normal function.
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

-- ============================================================
-- 20260730000015_pin_updated_at_search_path.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028122007_pin_updated_at_search_path.sql, reviewed individually.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- Pin the trigger helper's search_path and schema-qualify the clock function.
-- The helper runs only as a table trigger and does not need caller-controlled resolution.
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;

-- ============================================================
-- 20260730000016_service_role_data_api_grants.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028144612_service_role_data_api_grants.sql, reviewed individually.
-- ADAPTED for the candidate: release-prep's grant list names three tables
-- that are deliberately NOT restored — comment_private_reply_reservations
-- and comment_public_reply_reservations (row 13, reservations stay
-- unported) and removed_hosted_table (rows 9–11, AI stays out). GRANTs on
-- nonexistent tables would fail a fresh install, so they are removed.
-- public.data_deletion_requests (candidate Phase 2, service-role only by
-- design) is added to the service_role list in their place.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- Keep new self-hosted installations compatible with Supabase's explicit Data API grant defaults.
--
-- Application database reads/writes use the server-side createServiceClient()
-- factory. Do not grant anon/authenticated blanket access here: RLS and explicit
-- per-feature grants remain the boundary for any client-facing table access.
--
-- Supabase changes the default privileges for new public-schema objects on
-- 2026-10-30. These explicit grants also make existing migrations independent
-- of the historical auto-expose setting.

GRANT USAGE ON SCHEMA public TO service_role, authenticated;

-- Preserve the existing owner-scoped RLS access on core tables. These are
-- intentionally targeted grants; internal queue/settings/debug tables remain
-- service-role-only because they have no authenticated-user policies.
GRANT SELECT, UPDATE ON TABLE public.profiles TO authenticated;
GRANT SELECT, DELETE ON TABLE public.instagram_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.automations TO authenticated;
GRANT SELECT ON TABLE
  public.dm_jobs,
  public.dm_sent_log,
  public.automation_sessions,
  public.dm_logs,
  public.contacts
TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.profiles,
  public.instagram_accounts,
  public.automations,
  public.dm_jobs,
  public.dm_sent_log,
  public.automation_sessions,
  public.dm_logs,
  public.debug_events,
  public.app_settings,
  public.job_queue,
  public.dm_rate_events,
  public.contacts,
  public.data_deletion_requests,
  public.automation_follow_ups,
  public.recipient_opt_outs
TO service_role;

GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO service_role;

-- Ensure newly-created application tables/sequences remain reachable to the
-- server API under least privilege, even when project defaults stop exposing
-- new objects to anon/authenticated. Future SECURITY DEFINER functions must
-- still explicitly REVOKE EXECUTE from PUBLIC and grant only intended roles.
-- Remove legacy auto-expose defaults for future objects. Existing object
-- privileges are unchanged; access to current app tables is granted above.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE USAGE, SELECT ON SEQUENCES FROM anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon, authenticated, service_role;

-- Server-side app code uses createServiceClient(). Future objects stay private
-- to client roles by default and must receive a deliberate per-object grant.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT EXECUTE ON FUNCTIONS TO service_role;

-- ============================================================
-- 20260730000017_tighten_public_default_privileges.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028144658_tighten_public_default_privileges.sql, reviewed individually.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- Remove residual legacy default privileges on future public-schema objects.
--
-- The Data API migration revoked CRUD but older projects can also carry default
-- MAINTAIN, REFERENCES, TRIGGER, TRUNCATE, or sequence UPDATE privileges for
-- client roles. Clear all default privileges, then re-add only what the
-- server-side service client needs. Existing objects are not affected.

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE ALL PRIVILEGES ON TABLES FROM anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE ALL PRIVILEGES ON SEQUENCES FROM anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE ALL PRIVILEGES ON FUNCTIONS FROM PUBLIC, anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT EXECUTE ON FUNCTIONS TO service_role;

-- ============================================================
-- 20260730000018_restrict_legacy_object_grants.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028145034_restrict_legacy_object_grants.sql, reviewed individually.
-- ADAPTED for the candidate: the authenticated SELECT re-grant list drops
-- comment_private_reply_reservations, comment_public_reply_reservations
-- (row 13 — not restored) and removed_hosted_table (rows 9–11 — not restored);
-- GRANTs on nonexistent tables would fail a fresh install. All other
-- statements are verbatim.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- Remove legacy auto-expose privileges from existing application objects.
--
-- Supabase's default-grants rollout affects future objects only. Existing
-- objects keep prior grants, so explicitly strip client access from all public
-- tables/sequences/functions and then re-grant only the tables with intentional
-- owner-scoped policies. The server-side app uses service_role for DB access.

REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
REVOKE ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public FROM anon, authenticated;
REVOKE ALL PRIVILEGES ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon, authenticated;

-- Keep the precise authenticated access model aligned with the existing RLS
-- policies. Anonymous users get no direct table/function/sequence privileges.
GRANT SELECT, UPDATE ON TABLE public.profiles TO authenticated;
GRANT SELECT, DELETE ON TABLE public.instagram_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.automations TO authenticated;
GRANT SELECT ON TABLE
  public.dm_jobs,
  public.dm_sent_log,
  public.automation_sessions,
  public.dm_logs,
  public.contacts,
  public.automation_follow_ups,
  public.recipient_opt_outs
TO authenticated;

-- Restore function execution only to the trusted backend role.
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO service_role;

-- ============================================================
-- 20260730000019_move_pg_net_to_extensions.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 5 (Workstream 2) — DB hardening parity (row 31).
--
-- Ported from release-prep 20261028145957_move_pg_net_to_extensions.sql, reviewed individually.
-- Opt-in only: a no-op unless DB-side scheduling was explicitly enabled
-- (see …000014); with the default Cloudflare scheduler pg_net is not
-- installed and this migration deliberately does nothing.
-- Production already has this (RP applied it); this file exists for
-- fresh-install parity and is idempotent-safe.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- pg_net is non-relocatable. When database-side scheduling is explicitly
-- enabled, recreate pg_net in the extensions schema to clear the
-- extension_in_public warning while preserving the net.* API.
--
-- The default Open AutoDM scheduler is Cloudflare. In that configuration,
-- pg_cron/pg_net are not installed and this migration deliberately becomes
-- a no-op so production can keep a single scheduler.
--
-- To opt into DB-side scheduling, set this before applying the scheduler
-- extension migration and this migration:
--   ALTER DATABASE postgres SET open_autodm.enable_db_scheduler = 'true';
--
-- When enabled, this migration still aborts unless cron jobs are paused,
-- in-flight requests are finished, and the pg_net queue is empty.

DO $$
BEGIN
  IF current_setting('open_autodm.enable_db_scheduler', true) IS DISTINCT FROM 'true' THEN
    RAISE NOTICE 'Skipping pg_net relocation: DB-side scheduling is not enabled';
    RETURN;
  END IF;

  IF to_regclass('cron.job') IS NULL
     OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pg_net') THEN
    RAISE EXCEPTION 'DB-side scheduling opt-in requires pg_cron and pg_net to be installed first';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM cron.job
    WHERE active = true
      AND command ILIKE '%net.http_%'
  ) THEN
    RAISE EXCEPTION
      'Pause active pg_cron jobs that call net.http_* before moving pg_net';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM cron.job_run_details d
    JOIN cron.job j USING (jobid)
    WHERE j.command ILIKE '%net.http_%'
      AND d.status = 'running'
  ) THEN
    RAISE EXCEPTION
      'Wait for in-flight pg_cron jobs calling net.http_* to finish before moving pg_net';
  END IF;

  IF to_regclass('net.http_request_queue') IS NOT NULL
     AND EXISTS (SELECT 1 FROM net.http_request_queue) THEN
    RAISE EXCEPTION
      'Drain net.http_request_queue before moving pg_net';
  END IF;

  EXECUTE 'CREATE SCHEMA IF NOT EXISTS extensions';
  EXECUTE 'DROP EXTENSION pg_net';
  EXECUTE 'CREATE EXTENSION pg_net WITH SCHEMA extensions';
END
$$;

-- ============================================================
-- 20260730000020_comment_reply_reservations.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 6 — Comment reply reservations (parity row 13), adapted from
-- release-prep by individual review. Owner decision (Phase 6): preserve
-- release-prep's pre-send reservation behaviour.
--
-- Contents:
--   §A  comment_private_reply_reservations + its 4 RPCs — VERBATIM from
--       release-prep 20260731000004_comment_private_reply_reservation.sql.
--   §B  comment_public_reply_reservations + its 4 RPCs — the reservation
--       portion ONLY of release-prep 20260731000005_public_replies_and_ai.sql.
--       That file's other contents are deliberately NOT ported here: its
--       non-AI automation columns were already ported by the candidate's
--       20260730000005_public_reply_gate.sql (Phase 5), and its AI columns
--       / removed_hosted_table remain subject to the separate AI decision.
--
-- Table/RPC names and semantics are IDENTICAL to production (which already
-- has them from the release-prep migrations); this file exists for
-- fresh-install parity and is idempotent-safe where release-prep's was.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── §A: Private reply reservations (release-prep …000004, verbatim) ─────────

-- ═══════════════════════════════════════════════════════════════════════════
-- OpenDM - Comment Private Reply Reservation & Global Concurrency Guard
--
-- Guarantees the Meta invariant: AT MOST ONE private reply per comment
-- across ALL automations on the same Instagram account.
--
-- Prevents TOCTOU race conditions where multiple matching automations or
-- concurrent worker sessions simultaneously attempt to private-reply to the
-- same comment.
--
-- SECURITY HARDENED:
-- 1. All RPC functions run with an explicit empty search_path (SET search_path = '')
--    with all tables, views, and built-ins explicitly schema-qualified.
-- 2. Direct table and function execution privileges are revoked from PUBLIC, anon,
--    and authenticated, and granted strictly to service_role (and SELECT to authenticated
--    under RLS).
-- 3. Cross-entity account verification prevents passing mismatched automation IDs.
-- 4. Fail-closed: Stale in-flight reservations transition to failed and never
--    authorize a duplicate send.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.comment_private_reply_reservations (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  comment_id            TEXT        NOT NULL,
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  status                TEXT        NOT NULL DEFAULT 'reserved' CHECK (status IN ('reserved', 'sent', 'failed')),
  reserved_at           TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  sent_at               TIMESTAMPTZ,
  failed_at             TIMESTAMPTZ,
  failure_reason        TEXT,
  CONSTRAINT uq_comment_reservation UNIQUE (instagram_account_id, comment_id)
);

CREATE INDEX IF NOT EXISTS idx_comment_reservations_acc_status 
  ON public.comment_private_reply_reservations(instagram_account_id, status);

ALTER TABLE public.comment_private_reply_reservations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own comment reservations" ON public.comment_private_reply_reservations;
CREATE POLICY "Users can view own comment reservations"
  ON public.comment_private_reply_reservations FOR SELECT
  TO authenticated
  USING (EXISTS (SELECT 1 FROM public.automations a WHERE a.id = comment_private_reply_reservations.automation_id AND a.user_id = auth.uid()));

REVOKE ALL ON TABLE public.comment_private_reply_reservations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.comment_private_reply_reservations TO authenticated;
GRANT ALL ON TABLE public.comment_private_reply_reservations TO service_role;

-- ── 1: Atomic Reservation RPC ────────────────────────────────────────────────
-- Returns JSONB { authorized: boolean, status: string, reason: string }
CREATE OR REPLACE FUNCTION public.reserve_comment_private_reply(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_res RECORD;
  v_stale_interval INTERVAL := INTERVAL '10 minutes';
BEGIN
  -- Strict cross-entity validation: automation must belong to the specified instagram account
  IF NOT EXISTS (
    SELECT 1 FROM public.automations
    WHERE id = p_automation_id AND instagram_account_id = p_instagram_account_id
  ) THEN
    RETURN pg_catalog.jsonb_build_object(
      'authorized', false,
      'status', 'error',
      'reason', 'invalid_automation_account_pair'
    );
  END IF;

  -- Attempt initial insert
  INSERT INTO public.comment_private_reply_reservations (
    instagram_account_id,
    comment_id,
    automation_id,
    status,
    reserved_at
  )
  VALUES (
    p_instagram_account_id,
    p_comment_id,
    p_automation_id,
    'reserved',
    pg_catalog.now()
  )
  ON CONFLICT (instagram_account_id, comment_id) DO NOTHING
  RETURNING * INTO v_res;

  IF FOUND THEN
    RETURN pg_catalog.jsonb_build_object('authorized', true, 'status', 'reserved', 'reason', 'new_reservation');
  END IF;

  -- Conflict occurred: inspect existing reservation
  SELECT * INTO v_res
  FROM public.comment_private_reply_reservations
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id;

  -- Case 1: Already sent by any automation
  IF v_res.status = 'sent' THEN
    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'sent', 'reason', 'already_sent');
  END IF;

  -- Case 2: Permanent failure recorded
  IF v_res.status = 'failed' THEN
    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'failed', 'reason', 'previously_failed');
  END IF;

  -- Case 3: In-flight reservation that went stale (> 10 mins without confirm)
  -- FAIL CLOSED: Under Meta policy, an unconfirmed in-flight reservation may have delivered
  -- the DM before the worker crashed/timed out. Blindly re-authorizing a second send is unsafe.
  -- Transition stale reservation to 'failed' (stale_unconfirmed_abandoned) and return authorized: false.
  IF v_res.status = 'reserved' AND v_res.reserved_at < (pg_catalog.now() - v_stale_interval) THEN
    UPDATE public.comment_private_reply_reservations
    SET status = 'failed',
        failed_at = pg_catalog.now(),
        failure_reason = 'stale_unconfirmed_abandoned'
    WHERE id = v_res.id AND status = 'reserved';

    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'failed', 'reason', 'stale_unconfirmed_abandoned');
  END IF;

  -- Case 4: In-flight reservation still active (< 10 mins)
  RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', v_res.status, 'reason', 'reserved_by_other_or_active');
END;
$$;

-- ── 2: Confirm Send RPC ──────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.confirm_comment_private_reply_sent(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.comment_private_reply_reservations
  SET status = 'sent', sent_at = pg_catalog.now()
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id
    AND automation_id = p_automation_id
    AND status = 'reserved';
END;
$$;

-- ── 3: Release Reservation RPC (for pre-send delays / rate-limits) ────────────
CREATE OR REPLACE FUNCTION public.release_comment_private_reply(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.comment_private_reply_reservations
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id
    AND automation_id = p_automation_id
    AND status = 'reserved';
END;
$$;

-- ── 4: Mark Failed RPC (permanent error) ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.mark_comment_private_reply_failed(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID,
  p_failure_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.comment_private_reply_reservations
  SET status = 'failed', failed_at = pg_catalog.now(), failure_reason = p_failure_reason
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id
    AND automation_id = p_automation_id
    AND status = 'reserved';
END;
$$;

-- ── 5: Strict RPC Execution Privileges ───────────────────────────────────────
REVOKE ALL ON FUNCTION public.reserve_comment_private_reply(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_comment_private_reply(UUID, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.confirm_comment_private_reply_sent(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_comment_private_reply_sent(UUID, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.release_comment_private_reply(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_comment_private_reply(UUID, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.mark_comment_private_reply_failed(UUID, TEXT, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_comment_private_reply_failed(UUID, TEXT, UUID, TEXT) TO service_role;

-- ── §B: Public reply reservations (release-prep …000005 §2–§6, verbatim) ──

-- ── 2: Comment Public Reply Reservations Table ───────────────────────────────

CREATE TABLE IF NOT EXISTS public.comment_public_reply_reservations (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  comment_id            TEXT        NOT NULL,
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  status                TEXT        NOT NULL DEFAULT 'reserved' CHECK (status IN ('reserved', 'sent', 'failed')),
  reply_comment_id      TEXT,
  reserved_at           TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  sent_at               TIMESTAMPTZ,
  failed_at             TIMESTAMPTZ,
  failure_reason        TEXT,
  CONSTRAINT uq_comment_public_reply UNIQUE (instagram_account_id, comment_id)
);

CREATE INDEX IF NOT EXISTS idx_comment_pub_reservations_acc_status 
  ON public.comment_public_reply_reservations(instagram_account_id, status);

ALTER TABLE public.comment_public_reply_reservations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own comment public reservations" ON public.comment_public_reply_reservations;
CREATE POLICY "Users can view own comment public reservations"
  ON public.comment_public_reply_reservations FOR SELECT
  TO authenticated
  USING (EXISTS (SELECT 1 FROM public.automations a WHERE a.id = comment_public_reply_reservations.automation_id AND a.user_id = auth.uid()));

REVOKE ALL ON TABLE public.comment_public_reply_reservations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.comment_public_reply_reservations TO authenticated;
GRANT ALL ON TABLE public.comment_public_reply_reservations TO service_role;

-- ── 3: Atomic Public Reply Reservation RPC ───────────────────────────────────

CREATE OR REPLACE FUNCTION public.reserve_comment_public_reply(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_res RECORD;
  v_stale_interval INTERVAL := INTERVAL '10 minutes';
BEGIN
  -- Strict cross-entity validation: automation must belong to the specified instagram account
  IF NOT EXISTS (
    SELECT 1 FROM public.automations
    WHERE id = p_automation_id AND instagram_account_id = p_instagram_account_id
  ) THEN
    RETURN pg_catalog.jsonb_build_object(
      'authorized', false,
      'status', 'error',
      'reason', 'invalid_automation_account_pair'
    );
  END IF;

  -- Attempt initial insert
  INSERT INTO public.comment_public_reply_reservations (
    instagram_account_id,
    comment_id,
    automation_id,
    status,
    reserved_at
  )
  VALUES (
    p_instagram_account_id,
    p_comment_id,
    p_automation_id,
    'reserved',
    pg_catalog.now()
  )
  ON CONFLICT (instagram_account_id, comment_id) DO NOTHING
  RETURNING * INTO v_res;

  IF FOUND THEN
    RETURN pg_catalog.jsonb_build_object('authorized', true, 'status', 'reserved', 'reason', 'new_reservation');
  END IF;

  -- Conflict occurred: inspect existing reservation
  SELECT * INTO v_res
  FROM public.comment_public_reply_reservations
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id;

  -- Case 1: Already sent
  IF v_res.status = 'sent' THEN
    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'sent', 'reason', 'already_sent');
  END IF;

  -- Case 2: Permanent failure recorded
  IF v_res.status = 'failed' THEN
    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'failed', 'reason', 'previously_failed');
  END IF;

  -- Case 3: In-flight reservation that went stale (> 10 mins without confirm)
  -- Transition stale reservation to 'failed' and fail closed.
  IF v_res.status = 'reserved' AND v_res.reserved_at < (pg_catalog.now() - v_stale_interval) THEN
    UPDATE public.comment_public_reply_reservations
    SET status = 'failed',
        failed_at = pg_catalog.now(),
        failure_reason = 'stale_unconfirmed_abandoned'
    WHERE instagram_account_id = p_instagram_account_id
      AND comment_id = p_comment_id
      AND status = 'reserved';

    RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'failed', 'reason', 'stale_unconfirmed_abandoned');
  END IF;

  -- Case 4: In-flight active reservation held by another worker
  RETURN pg_catalog.jsonb_build_object('authorized', false, 'status', 'reserved', 'reason', 'in_flight');
END;
$$;

-- ── 4: Confirm Public Reply Sent RPC ─────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.confirm_comment_public_reply_sent(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_reply_comment_id TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.comment_public_reply_reservations
  SET status = 'sent',
      sent_at = pg_catalog.now(),
      reply_comment_id = p_reply_comment_id
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id
    AND status = 'reserved';
END;
$$;

-- ── 5: Release Public Reply Reservation RPC ──────────────────────────────────

CREATE OR REPLACE FUNCTION public.release_comment_public_reply(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_automation_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.comment_public_reply_reservations
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id
    AND automation_id = p_automation_id
    AND status = 'reserved';
END;
$$;

-- ── 6: Mark Public Reply Failed RPC ──────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.mark_comment_public_reply_failed(
  p_instagram_account_id UUID,
  p_comment_id TEXT,
  p_failure_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.comment_public_reply_reservations
  SET status = 'failed',
      failed_at = pg_catalog.now(),
      failure_reason = p_failure_reason
  WHERE instagram_account_id = p_instagram_account_id
    AND comment_id = p_comment_id;
END;
$$;

-- Revoke execute from public/anon/authenticated and grant strictly to service_role
REVOKE ALL ON FUNCTION public.reserve_comment_public_reply(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_comment_public_reply(UUID, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.confirm_comment_public_reply_sent(UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_comment_public_reply_sent(UUID, TEXT, TEXT) TO service_role;

REVOKE ALL ON FUNCTION public.release_comment_public_reply(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_comment_public_reply(UUID, TEXT, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.mark_comment_public_reply_failed(UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_comment_public_reply_failed(UUID, TEXT, TEXT) TO service_role;

-- ============================================================
-- 20260730000022_inbound_webhook_rate_limit.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 10.4 Workstream C — S-07: inbound webhook rate limiting store.
--
-- Backs src/lib/automation/inboundRateLimit.ts. One row per DISTINCT
-- verified webhook event, keyed on the payload's entry id (the IG account
-- IGSID taken from the HMAC-verified body — never an IP or client header).
-- The UNIQUE (ig_account_id, event_key) constraint is the duplicate
-- detector: a Meta retry of an already-seen event is classified, never
-- re-counted. Rows with decision='admitted' inside the rolling window are
-- the rate-limit count; decision='shed' rows exist so an excess event is
-- RECORDED (observable, idempotent on retry) instead of silently dropped.
--
-- ig_account_id is TEXT with NO foreign key on purpose: admission runs
-- BEFORE the instagram_accounts lookup (and must also bound work for
-- entries that resolve to no connected account), so it keys on the
-- verified payload identity exactly as delivered.
--
-- FILE ONLY — never applied by the readiness work. NOT part of the
-- approved deploy apply-list (000002 + 000003 + 000021): applying this
-- migration requires its OWN explicit owner approval. Until it is
-- applied, the check_and_record_inbound_event RPC is absent and the
-- TypeScript limiter fails OPEN (verified ingestion proceeds exactly as
-- before this change; the job_queue dedupe + outbound DM limiter still
-- protect the account).
--
-- Idempotent by construction (IF NOT EXISTS / CREATE OR REPLACE /
-- DROP-free grants), so a re-run is safe — verified in the Phase 10.4
-- local rehearsal.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.inbound_webhook_events (
  id            BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ig_account_id TEXT        NOT NULL,
  event_key     TEXT        NOT NULL,
  decision      TEXT        NOT NULL CHECK (decision IN ('admitted', 'shed')),
  received_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_inbound_webhook_events_account_event UNIQUE (ig_account_id, event_key)
);

CREATE INDEX IF NOT EXISTS idx_inbound_webhook_events_window
  ON public.inbound_webhook_events (ig_account_id, received_at DESC);

-- Service-role only (the app's data path; mirrors dm_rate_events).
ALTER TABLE public.inbound_webhook_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.inbound_webhook_events FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.inbound_webhook_events TO service_role;

-- ── RPC: atomic duplicate-check + sliding-window admission ─────────────────
-- Single transaction with a per-account advisory lock (the same pattern as
-- check_and_record_dm_rate_limit), so concurrent serverless invocations
-- can neither double-admit one event nor overshoot the window limit.
--
-- Returns:
--   decision     'admitted'  — first sight of this event, inside the limit;
--                              the caller may process it.
--                'duplicate' — this event was already admitted before
--                              (Meta retry); the caller must NOT process it
--                              again and it consumed NO additional quota.
--                'shed'      — first sight of this event but the account is
--                              at its window limit (or a retry of an event
--                              previously shed); recorded, not processed.
--   window_count admitted events for the account inside the window AFTER
--                this call (for a 'shed'/'duplicate' result: unchanged).
CREATE OR REPLACE FUNCTION public.check_and_record_inbound_event(
  p_ig_account_id  TEXT,
  p_event_key      TEXT,
  p_limit          INTEGER,
  p_window_seconds INTEGER
)
RETURNS TABLE (decision TEXT, window_count INTEGER)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_existing TEXT;
  v_count    INTEGER;
BEGIN
  -- Serialize concurrent checks for the same account within this transaction
  PERFORM pg_advisory_xact_lock(hashtext(p_ig_account_id));

  -- Opportunistic cleanup of expired window entries for this account
  DELETE FROM public.inbound_webhook_events
  WHERE ig_account_id = p_ig_account_id
    AND received_at < NOW() - make_interval(secs => p_window_seconds);

  SELECT e.decision INTO v_existing
  FROM public.inbound_webhook_events e
  WHERE e.ig_account_id = p_ig_account_id AND e.event_key = p_event_key;

  SELECT COUNT(*) INTO v_count
  FROM public.inbound_webhook_events e
  WHERE e.ig_account_id = p_ig_account_id
    AND e.decision = 'admitted'
    AND e.received_at > NOW() - make_interval(secs => p_window_seconds);

  IF v_existing IS NOT NULL THEN
    -- A retry never consumes quota and never changes its classification:
    -- admitted -> duplicate (cheap ack), shed -> shed (idempotent shed).
    RETURN QUERY SELECT
      CASE WHEN v_existing = 'admitted' THEN 'duplicate' ELSE 'shed' END::TEXT,
      v_count;
    RETURN;
  END IF;

  IF v_count >= p_limit THEN
    INSERT INTO public.inbound_webhook_events (ig_account_id, event_key, decision)
    VALUES (p_ig_account_id, p_event_key, 'shed');
    RETURN QUERY SELECT 'shed'::TEXT, v_count;
    RETURN;
  END IF;

  INSERT INTO public.inbound_webhook_events (ig_account_id, event_key, decision)
  VALUES (p_ig_account_id, p_event_key, 'admitted');
  RETURN QUERY SELECT 'admitted'::TEXT, v_count + 1;
END;
$$;

REVOKE ALL ON FUNCTION public.check_and_record_inbound_event(TEXT, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_and_record_inbound_event(TEXT, TEXT, INTEGER, INTEGER) TO service_role;

GRANT EXECUTE ON FUNCTION public.cleanup_old_rows() TO service_role;

-- ============================================================
-- 20260730000023_card_images_storage_owner_policies.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 10.4 (Workstream D) — S-08: card-images storage policy hardening.
--
-- Ownership model (proven from source, see phase10.4-scratch-D-storage.md):
-- the ONLY storage write path in the codebase is processCardImages() in
-- src/hooks/useAutomations.ts, which uploads through the browser client
-- (anon key + user session => Postgres role `authenticated`) to the path
--   `${session.user.id}/${Date.now()}-${random}.${ext}`
-- i.e. the first folder of EVERY authenticated write is the uploader's
-- auth user id (auth.uid()). No service-role code touches storage, no
-- code path calls storage .remove(), and uploads use upsert:false.
--
-- State this migration fixes (after …000001 + …000010):
--   INSERT "Auth users upload card images"  — bucket-wide: ANY authenticated
--     user could INSERT under ANY path, including another user's folder.
--   UPDATE — no policy existed, so authenticated UPDATE was deny-all.
--     An owner-scoped UPDATE policy is added so the posture is explicit
--     and a future upsert to the owner's OWN folder works, while a
--     cross-user overwrite stays impossible.
--   DELETE — …000010 already restricted deletion to the uploading owner
--     via the server-set owner/owner_id columns. It is re-expressed here
--     with the same folder predicate as INSERT/UPDATE so all three write
--     verbs share ONE canonical ownership rule. This is equivalent for
--     every object the app can create (under the tightened INSERT policy
--     an object can only land in a folder by that folder's owner or by
--     the service role) and strictly better for service-role-copied
--     objects sitting in a user's folder (owner column NULL there).
--
-- Deliberately UNCHANGED:
--   SELECT "Public read card images" (TO public) — required: Meta fetches
--     the public card-image URLs server-side; the bucket is public-read
--     by design (…000001, bucket public = true).
--   service_role — bypasses RLS entirely; no policy is needed or added,
--     so admin/service operations are unaffected.
--   …000010 §1 (app_settings.owner_user_id) — untouched.
--
-- Re-runnable: every statement is DROP POLICY IF EXISTS + CREATE POLICY.
-- FILE ONLY — never applied by the readiness work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── 1. INSERT: owner folder only ───────────────────────────────────────────
DROP POLICY IF EXISTS "Auth users upload card images" ON storage.objects;
DROP POLICY IF EXISTS "Auth users upload own card images" ON storage.objects;

CREATE POLICY "Auth users upload own card images"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'card-images'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  );

-- ── 2. UPDATE: owner folder only (USING + WITH CHECK, so an update can ────
-- ── neither touch another user's object nor move an object out of the ────
-- ── owner's own folder) ────────────────────────────────────────────────────
DROP POLICY IF EXISTS "Auth users update own card images" ON storage.objects;

CREATE POLICY "Auth users update own card images"
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'card-images'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  )
  WITH CHECK (
    bucket_id = 'card-images'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  );

-- ── 3. DELETE: owner folder only (supersedes …000010 §2's owner-column ─────
-- ── predicate with the canonical folder predicate; same policy name) ──────
DROP POLICY IF EXISTS "Auth users delete card images" ON storage.objects;
DROP POLICY IF EXISTS "Auth users delete own card images" ON storage.objects;

CREATE POLICY "Auth users delete own card images"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'card-images'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  );

-- ============================================================
-- 20260730000024_tenancy_core.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 13 (productization COPY ONLY) — Tenancy core: workspaces,
-- memberships, invitations + membership helper functions.
-- Implements the Phase 11 design (saas/phase11-multitenancy-architecture.md
-- §B.2–B.4). 
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list. That list is UNCHANGED:
-- 000021 required; 000002/000003 conditional; 000022/000023 candidate-only.
-- This file must never be applied to production under the release gates. ***
--
-- RLS follows the Supabase guidance used in Phase 11: grants AND policies
-- per table; a separate policy per operation, always TO authenticated;
-- policy filter columns indexed; (select auth.uid()) wrapping; SECURITY
-- DEFINER helpers with search_path = '' and schema-qualified names;
-- authorization NEVER from raw_user_meta_data (user-editable) — role
-- lives only in workspace_memberships.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── Role enum ──────────────────────────────────────────────────────────────
DO $$ BEGIN
  CREATE TYPE public.workspace_role AS ENUM ('owner', 'admin', 'member');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ── workspaces ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.workspaces (
  id         UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  name       TEXT        NOT NULL,
  created_by UUID        NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_workspaces_created_by ON public.workspaces(created_by);
CREATE TRIGGER workspaces_updated_at BEFORE UPDATE ON public.workspaces
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ── workspace_memberships ──────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.workspace_memberships (
  workspace_id UUID               NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  user_id      UUID               NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role         public.workspace_role NOT NULL,
  invited_by   UUID               REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at   TIMESTAMPTZ        NOT NULL DEFAULT NOW(),
  PRIMARY KEY (workspace_id, user_id)
);
-- The composite PK leads with workspace_id, so user_id needs its own index.
CREATE INDEX IF NOT EXISTS idx_memberships_user_id ON public.workspace_memberships(user_id);
CREATE INDEX IF NOT EXISTS idx_memberships_workspace_role ON public.workspace_memberships(workspace_id, role);

-- ── Helper functions (SECURITY DEFINER — break policy recursion) ──────────
CREATE OR REPLACE FUNCTION public.workspace_role(p_workspace_id UUID)
RETURNS public.workspace_role
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT m.role FROM public.workspace_memberships m
  WHERE m.workspace_id = p_workspace_id AND m.user_id = (SELECT auth.uid())
$$;
REVOKE ALL ON FUNCTION public.workspace_role(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.workspace_role(UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.is_workspace_member(p_workspace_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT public.workspace_role(p_workspace_id) IS NOT NULL $$;
REVOKE ALL ON FUNCTION public.is_workspace_member(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_workspace_member(UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.has_workspace_role(p_workspace_id UUID, p_roles public.workspace_role[])
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT public.workspace_role(p_workspace_id) = ANY (p_roles) $$;
REVOKE ALL ON FUNCTION public.has_workspace_role(UUID, public.workspace_role[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_workspace_role(UUID, public.workspace_role[]) TO authenticated, service_role;

-- ── RLS: workspaces ────────────────────────────────────────────────────────
ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.workspaces FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.workspaces TO authenticated;
GRANT ALL ON TABLE public.workspaces TO service_role;

DROP POLICY IF EXISTS workspaces_select_member ON public.workspaces;
CREATE POLICY workspaces_select_member ON public.workspaces
  FOR SELECT TO authenticated USING (public.is_workspace_member(id));
DROP POLICY IF EXISTS workspaces_insert_creator ON public.workspaces;
CREATE POLICY workspaces_insert_creator ON public.workspaces
  FOR INSERT TO authenticated WITH CHECK ((SELECT auth.uid()) = created_by);
DROP POLICY IF EXISTS workspaces_update_owner_admin ON public.workspaces;
CREATE POLICY workspaces_update_owner_admin ON public.workspaces
  FOR UPDATE TO authenticated
  USING (public.workspace_role(id) = ANY (ARRAY['owner','admin']::public.workspace_role[]))
  WITH CHECK (public.workspace_role(id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS workspaces_delete_owner ON public.workspaces;
CREATE POLICY workspaces_delete_owner ON public.workspaces
  FOR DELETE TO authenticated USING (public.workspace_role(id) = 'owner');

-- ── RLS: workspace_memberships ─────────────────────────────────────────────
ALTER TABLE public.workspace_memberships ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.workspace_memberships FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.workspace_memberships TO authenticated;
GRANT ALL ON TABLE public.workspace_memberships TO service_role;

DROP POLICY IF EXISTS memberships_select_member ON public.workspace_memberships;
CREATE POLICY memberships_select_member ON public.workspace_memberships
  FOR SELECT TO authenticated USING (public.is_workspace_member(workspace_id));
DROP POLICY IF EXISTS memberships_insert_owner_admin ON public.workspace_memberships;
CREATE POLICY memberships_insert_owner_admin ON public.workspace_memberships
  FOR INSERT TO authenticated
  WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS memberships_update_owner_admin ON public.workspace_memberships;
CREATE POLICY memberships_update_owner_admin ON public.workspace_memberships
  FOR UPDATE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin']::public.workspace_role[]))
  WITH CHECK (public.has_workspace_role(workspace_id, ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS memberships_delete_owner_or_self ON public.workspace_memberships;
CREATE POLICY memberships_delete_owner_or_self ON public.workspace_memberships
  FOR DELETE TO authenticated
  USING (public.workspace_role(workspace_id) = 'owner' OR (SELECT auth.uid()) = user_id);
-- NOTE: the "last owner cannot be demoted/removed" guard cannot be a plain
-- policy (it needs a count); it is an RPC/app-layer responsibility per
-- Phase 11 §B.4.2 and is NOT enforced by these policies.

-- ── workspace_invitations ──────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.workspace_invitations (
  id           UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID        NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  email        TEXT        NOT NULL,
  role         public.workspace_role NOT NULL CHECK (role <> 'owner'),
  token_hash   TEXT        NOT NULL,
  invited_by   UUID        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  expires_at   TIMESTAMPTZ NOT NULL,
  accepted_at  TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_invitations_token_hash ON public.workspace_invitations(token_hash);
CREATE INDEX IF NOT EXISTS idx_invitations_workspace ON public.workspace_invitations(workspace_id);
CREATE INDEX IF NOT EXISTS idx_invitations_email ON public.workspace_invitations(email);

ALTER TABLE public.workspace_invitations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.workspace_invitations FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.workspace_invitations TO authenticated;
GRANT ALL ON TABLE public.workspace_invitations TO service_role;

DROP POLICY IF EXISTS invitations_select_owner_admin ON public.workspace_invitations;
CREATE POLICY invitations_select_owner_admin ON public.workspace_invitations
  FOR SELECT TO authenticated USING (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS invitations_insert_owner_admin ON public.workspace_invitations;
CREATE POLICY invitations_insert_owner_admin ON public.workspace_invitations
  FOR INSERT TO authenticated WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS invitations_update_owner_admin ON public.workspace_invitations;
CREATE POLICY invitations_update_owner_admin ON public.workspace_invitations
  FOR UPDATE TO authenticated
  USING (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]))
  WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS invitations_delete_owner_admin ON public.workspace_invitations;
CREATE POLICY invitations_delete_owner_admin ON public.workspace_invitations
  FOR DELETE TO authenticated USING (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
-- Invite ACCEPTANCE is deliberately not a table operation for invitees:
-- it goes through a future definer RPC (Phase 11 §B.4.3), not designed here.

-- ============================================================
-- 20260730000025_workspace_settings_platform.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 13 (productization COPY ONLY) — workspace_settings (per-workspace
-- half of the app_settings split, Phase 11 §B.5), platform_config +
-- removed_hosted_table (service-only), removed_hosted_table.
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list (000021 required;
-- 000002/000003 conditional; 000022/000023 candidate-only). ***
--
-- The existing public.app_settings table and ALL its consumers are
-- deliberately NOT altered by this file.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── workspace_settings ─────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.workspace_settings (
  workspace_id                  UUID        PRIMARY KEY REFERENCES public.workspaces(id) ON DELETE CASCADE,
  timezone                      TEXT,
  ai_drafting_enabled           BOOLEAN     NOT NULL DEFAULT true,
  script_writer_enabled         BOOLEAN     NOT NULL DEFAULT true,
  default_public_reply_enabled  BOOLEAN,
  updated_at                    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE TRIGGER workspace_settings_updated_at BEFORE UPDATE ON public.workspace_settings
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.workspace_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.workspace_settings FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.workspace_settings TO authenticated;
GRANT ALL ON TABLE public.workspace_settings TO service_role;

DROP POLICY IF EXISTS ws_settings_select_member ON public.workspace_settings;
CREATE POLICY ws_settings_select_member ON public.workspace_settings
  FOR SELECT TO authenticated USING (public.is_workspace_member(workspace_id));
DROP POLICY IF EXISTS ws_settings_insert_owner_admin ON public.workspace_settings;
CREATE POLICY ws_settings_insert_owner_admin ON public.workspace_settings
  FOR INSERT TO authenticated WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS ws_settings_update_owner_admin ON public.workspace_settings;
CREATE POLICY ws_settings_update_owner_admin ON public.workspace_settings
  FOR UPDATE TO authenticated
  USING (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]))
  WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
-- No authenticated DELETE policy: the row dies by workspace cascade only.

-- ── platform_config (service-only; successor posture of app_settings) ─────
CREATE TABLE IF NOT EXISTS public.platform_config (
  id                           INTEGER     PRIMARY KEY CHECK (id = 1),
  meta_app_id                  TEXT,
  meta_app_secret_encrypted    TEXT,
  meta_fb_app_secret_encrypted TEXT,
  secret_key_version           INTEGER     NOT NULL DEFAULT 1,
  webhook_verify_token         TEXT,
  setup_completed              BOOLEAN     NOT NULL DEFAULT false,
  created_at                   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at                   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE TRIGGER platform_config_updated_at BEFORE UPDATE ON public.platform_config
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
ALTER TABLE public.platform_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.platform_config FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.platform_config TO service_role;
-- Deliberately NO policies for anon/authenticated: platform-only.
INSERT INTO public.platform_config (id) VALUES (1) ON CONFLICT (id) DO NOTHING;


-- ============================================================
-- 20260730000026_instagram_workspace_binding.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase 13 (productization COPY ONLY) — Instagram account → workspace
-- binding (Phase 11 §B.6). Two additive pieces, both inert for the
-- existing release:
--   1. instagram_accounts gains a NULLABLE workspace_id (backfill +
--      NOT NULL are later, separately-gated steps per Phase 11 §B.8 —
--      NOT done here). Existing policies on instagram_accounts are NOT
--      altered by this file.
--   2. workspace_instagram_accounts mapping table recording the binding
--      + who connected the account, with membership-based RLS.
-- The global UNIQUE (instagram_user_id) invariant is KEPT (one workspace
-- per IG account, platform-wide).
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list (000021 required;
-- 000002/000003 conditional; 000022/000023 candidate-only). ***
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TABLE public.instagram_accounts
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE SET NULL;
ALTER TABLE public.instagram_accounts
  ADD COLUMN IF NOT EXISTS connected_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_instagram_accounts_workspace ON public.instagram_accounts(workspace_id);

CREATE TABLE IF NOT EXISTS public.workspace_instagram_accounts (
  workspace_id         UUID        NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  instagram_account_id UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  connected_by         UUID        NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (workspace_id, instagram_account_id),
  UNIQUE (instagram_account_id)  -- an IG account binds to exactly one workspace
);
CREATE INDEX IF NOT EXISTS idx_ws_ig_accounts_workspace ON public.workspace_instagram_accounts(workspace_id);

ALTER TABLE public.workspace_instagram_accounts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.workspace_instagram_accounts FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON TABLE public.workspace_instagram_accounts TO authenticated;
GRANT ALL ON TABLE public.workspace_instagram_accounts TO service_role;

DROP POLICY IF EXISTS ws_ig_select_member ON public.workspace_instagram_accounts;
CREATE POLICY ws_ig_select_member ON public.workspace_instagram_accounts
  FOR SELECT TO authenticated USING (public.is_workspace_member(workspace_id));
DROP POLICY IF EXISTS ws_ig_insert_owner_admin ON public.workspace_instagram_accounts;
CREATE POLICY ws_ig_insert_owner_admin ON public.workspace_instagram_accounts
  FOR INSERT TO authenticated WITH CHECK (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
DROP POLICY IF EXISTS ws_ig_delete_owner_admin ON public.workspace_instagram_accounts;
CREATE POLICY ws_ig_delete_owner_admin ON public.workspace_instagram_accounts
  FOR DELETE TO authenticated USING (public.workspace_role(workspace_id) = ANY (ARRAY['owner','admin']::public.workspace_role[]));
-- No UPDATE policy: rebinding = delete + insert, both owner/admin-gated,
-- and the callback's reject-on-foreign-workspace rule (Phase 11 §B.6)
-- is enforced server-side in the connect flow.

-- ============================================================
-- 20260730000030_workspace_role_viewer.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase B / Programme 16 (productization COPY ONLY) — Add the 'viewer'
-- role to the workspace_role enum (Programme 16 role model:
-- owner / admin / member / viewer; viewer = read-only).
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list. That list is UNCHANGED:
-- 000021 required; 000002/000003 conditional; 000022/000023
-- candidate-only; …000024–…000029 are Phase 13/14 copy-only artifacts.
-- This file (…000030) is likewise NOT on the frozen apply-list and must
-- never be applied to production under the release gates. ***
--
-- This file contains ONLY the enum addition (plus comments) on purpose:
-- in PostgreSQL a newly added enum value cannot be USED in the same
-- transaction that adds it, so every statement that references 'viewer'
-- (policies, RPCs, checks) lives in …000031 or later files.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TYPE public.workspace_role ADD VALUE IF NOT EXISTS 'viewer';

-- ============================================================
-- 20260730000031_workspace_membership_rpcs.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase B / Programme 16 (productization COPY ONLY) — Workspace membership
-- RPCs: create-workspace bootstrap, invitation acceptance, role change and
-- member removal with the last-owner guard. These close the gaps recorded
-- against …000024 (Phase 11 §B.4.1 bootstrap, §B.4.2 last-owner guard,
-- §B.4.3 invitation acceptance).
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list. That list is UNCHANGED:
-- 000021 required; 000002/000003 conditional; 000022/000023
-- candidate-only; …000024–…000030 are copy-only artifacts.
-- This file (…000031) is likewise NOT on the frozen apply-list and must
-- never be applied to production under the release gates. ***
--
-- Posture (same as …000024): every function is SECURITY DEFINER with
-- search_path = '' and schema-qualified names throughout; authorization
-- derives ONLY from (select auth.uid()) + workspace_memberships rows —
-- never from raw_user_meta_data or any user-editable metadata. All error
-- messages are generic and non-sensitive (no token, email, or row data
-- beyond what the caller already supplied).
--
-- Prerequisite: …000030 must be applied in an EARLIER transaction than
-- this file — the 'viewer' enum value added there may not be used in the
-- transaction that created it. This file does not reference 'viewer'
-- literally, but the functions accept/return the full workspace_role
-- enum, so the ordering is required regardless.
-- ═══════════════════════════════════════════════════════════════════════════

-- digest() (used to hash invitation tokens) is provided by pgcrypto.
-- On Supabase, pgcrypto is pre-installed in the `extensions` schema,
-- which is why the call below is qualified as extensions.digest(...):
-- with search_path = '' an unqualified call would not resolve.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ── create_workspace ───────────────────────────────────────────────────────
-- Atomically creates the workspace AND the creator's owner membership.
-- A direct table INSERT by the creator cannot do this safely (the
-- membership policy requires already being owner/admin), so bootstrap
-- goes through this definer RPC.
CREATE OR REPLACE FUNCTION public.create_workspace(p_name TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor UUID := (SELECT auth.uid());
  v_workspace_id UUID;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) = 0 THEN
    RAISE EXCEPTION 'workspace name must not be blank';
  END IF;

  INSERT INTO public.workspaces (name, created_by)
  VALUES (btrim(p_name), v_actor)
  RETURNING id INTO v_workspace_id;

  INSERT INTO public.workspace_memberships (workspace_id, user_id, role)
  VALUES (v_workspace_id, v_actor, 'owner'::public.workspace_role);

  RETURN v_workspace_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_workspace(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_workspace(TEXT) TO authenticated, service_role;

-- ── accept_workspace_invitation ────────────────────────────────────────────
-- Invitees have NO direct table access to workspace_invitations by design
-- (…000024 grants SELECT only to owner/admin members). Acceptance is
-- therefore definer-only: the caller presents the raw token, the function
-- hashes it (sha256 hex — the table stores only token_hash), verifies the
-- invitation is live, and verifies the caller's VERIFIED account email
-- (auth.users.email, written by Supabase Auth — never raw_user_meta_data)
-- matches the invited email before creating the membership.
CREATE OR REPLACE FUNCTION public.accept_workspace_invitation(p_token TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor UUID := (SELECT auth.uid());
  v_token_hash TEXT;
  v_invitation public.workspace_invitations%ROWTYPE;
  v_caller_email TEXT;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;
  IF p_token IS NULL OR length(btrim(p_token)) = 0 THEN
    RAISE EXCEPTION 'invitation token is required';
  END IF;

  v_token_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');

  SELECT * INTO v_invitation
  FROM public.workspace_invitations
  WHERE token_hash = v_token_hash
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'invitation not found';
  END IF;
  IF v_invitation.accepted_at IS NOT NULL THEN
    RAISE EXCEPTION 'invitation already accepted';
  END IF;
  IF v_invitation.expires_at <= NOW() THEN
    RAISE EXCEPTION 'invitation expired';
  END IF;
  -- Defence in depth: the table CHECK already forbids role = 'owner'.
  IF v_invitation.role = 'owner'::public.workspace_role THEN
    RAISE EXCEPTION 'invitation role is not acceptable';
  END IF;

  SELECT email INTO v_caller_email FROM auth.users WHERE id = v_actor;
  IF v_caller_email IS NULL
     OR lower(btrim(v_caller_email)) <> lower(btrim(v_invitation.email)) THEN
    RAISE EXCEPTION 'invitation email does not match the signed-in account';
  END IF;

  -- PK (workspace_id, user_id) protects against duplicates if the invitee
  -- is already a member (e.g. via a second invitation): accept succeeds
  -- without duplicating or changing the existing membership.
  INSERT INTO public.workspace_memberships (workspace_id, user_id, role, invited_by)
  VALUES (v_invitation.workspace_id, v_actor, v_invitation.role, v_invitation.invited_by)
  ON CONFLICT (workspace_id, user_id) DO NOTHING;

  UPDATE public.workspace_invitations
  SET accepted_at = NOW()
  WHERE id = v_invitation.id;

  RETURN v_invitation.workspace_id;
END;
$$;
REVOKE ALL ON FUNCTION public.accept_workspace_invitation(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_workspace_invitation(TEXT) TO authenticated, service_role;

-- ── change_member_role ─────────────────────────────────────────────────────
-- Rules: actor must be owner or admin of the workspace; only an owner may
-- grant the 'owner' role; an admin may not modify an owner's role; a
-- non-owner may not change their own role; LAST-OWNER GUARD — the
-- workspace's only owner cannot be demoted (including by themselves).
CREATE OR REPLACE FUNCTION public.change_member_role(
  p_workspace_id UUID,
  p_target_user_id UUID,
  p_new_role public.workspace_role
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor UUID := (SELECT auth.uid());
  v_actor_role public.workspace_role;
  v_target_role public.workspace_role;
  v_owner_count BIGINT;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;
  IF p_workspace_id IS NULL OR p_target_user_id IS NULL OR p_new_role IS NULL THEN
    RAISE EXCEPTION 'workspace, target user and new role are required';
  END IF;

  SELECT role INTO v_actor_role FROM public.workspace_memberships
  WHERE workspace_id = p_workspace_id AND user_id = v_actor;
  IF v_actor_role IS NULL THEN
    RAISE EXCEPTION 'actor is not a member of this workspace';
  END IF;
  IF v_actor_role NOT IN ('owner'::public.workspace_role, 'admin'::public.workspace_role) THEN
    RAISE EXCEPTION 'only an owner or admin may change member roles';
  END IF;

  SELECT role INTO v_target_role FROM public.workspace_memberships
  WHERE workspace_id = p_workspace_id AND user_id = p_target_user_id;
  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'target user is not a member of this workspace';
  END IF;

  IF p_new_role = 'owner'::public.workspace_role
     AND v_actor_role <> 'owner'::public.workspace_role THEN
    RAISE EXCEPTION 'only an owner may grant the owner role';
  END IF;
  IF v_target_role = 'owner'::public.workspace_role
     AND v_actor_role <> 'owner'::public.workspace_role THEN
    RAISE EXCEPTION 'an admin may not modify an owner''s role';
  END IF;
  IF p_target_user_id = v_actor
     AND v_actor_role <> 'owner'::public.workspace_role THEN
    RAISE EXCEPTION 'members cannot change their own role';
  END IF;

  -- LAST-OWNER GUARD (also covers sole-owner self-demotion).
  IF v_target_role = 'owner'::public.workspace_role
     AND p_new_role <> 'owner'::public.workspace_role THEN
    SELECT count(*) INTO v_owner_count FROM public.workspace_memberships
    WHERE workspace_id = p_workspace_id AND role = 'owner'::public.workspace_role;
    IF v_owner_count <= 1 THEN
      RAISE EXCEPTION 'cannot demote the last owner of a workspace';
    END IF;
  END IF;

  UPDATE public.workspace_memberships
  SET role = p_new_role
  WHERE workspace_id = p_workspace_id AND user_id = p_target_user_id;
END;
$$;
REVOKE ALL ON FUNCTION public.change_member_role(UUID, UUID, public.workspace_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.change_member_role(UUID, UUID, public.workspace_role) TO authenticated, service_role;

-- ── remove_member ──────────────────────────────────────────────────────────
-- Rules: actor must be owner/admin of the workspace OR the target
-- themselves (leaving); an admin may not remove an owner; LAST-OWNER
-- GUARD — the workspace's only owner cannot be removed, even by
-- themselves (they must transfer ownership or delete the workspace).
CREATE OR REPLACE FUNCTION public.remove_member(
  p_workspace_id UUID,
  p_target_user_id UUID
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor UUID := (SELECT auth.uid());
  v_actor_role public.workspace_role;
  v_target_role public.workspace_role;
  v_owner_count BIGINT;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;
  IF p_workspace_id IS NULL OR p_target_user_id IS NULL THEN
    RAISE EXCEPTION 'workspace and target user are required';
  END IF;

  SELECT role INTO v_target_role FROM public.workspace_memberships
  WHERE workspace_id = p_workspace_id AND user_id = p_target_user_id;
  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'target user is not a member of this workspace';
  END IF;

  IF p_target_user_id <> v_actor THEN
    SELECT role INTO v_actor_role FROM public.workspace_memberships
    WHERE workspace_id = p_workspace_id AND user_id = v_actor;
    IF v_actor_role IS NULL
       OR v_actor_role NOT IN ('owner'::public.workspace_role, 'admin'::public.workspace_role) THEN
      RAISE EXCEPTION 'only an owner or admin may remove another member';
    END IF;
    IF v_target_role = 'owner'::public.workspace_role
       AND v_actor_role <> 'owner'::public.workspace_role THEN
      RAISE EXCEPTION 'an admin may not remove an owner';
    END IF;
  END IF;

  -- LAST-OWNER GUARD (applies to self-removal too).
  IF v_target_role = 'owner'::public.workspace_role THEN
    SELECT count(*) INTO v_owner_count FROM public.workspace_memberships
    WHERE workspace_id = p_workspace_id AND role = 'owner'::public.workspace_role;
    IF v_owner_count <= 1 THEN
      RAISE EXCEPTION 'cannot remove the last owner of a workspace; transfer ownership or delete the workspace instead';
    END IF;
  END IF;

  DELETE FROM public.workspace_memberships
  WHERE workspace_id = p_workspace_id AND user_id = p_target_user_id;
END;
$$;
REVOKE ALL ON FUNCTION public.remove_member(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_member(UUID, UUID) TO authenticated, service_role;

-- ============================================================
-- 20260730000032_tenant_data_isolation.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase C / Programme 16 (productization COPY ONLY) — Tenant data
-- isolation for the pre-tenancy core tables: nullable workspace_id +
-- backfill from the owning Instagram account, composite tenant-integrity
-- foreign keys, and membership-based RLS in a DUAL-POLICY TRANSITION
-- WINDOW (Phase 11 §B.8).
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list. That list is UNCHANGED:
-- 000021 required; 000002/000003 conditional; 000022/000023
-- candidate-only; …000024–…000031 are copy-only artifacts.
-- This file (…000032) is likewise NOT on the frozen apply-list and must
-- never be applied to production under the release gates. ***
--
-- TRANSITIONAL SEMANTICS (deliberate, Phase 11 dual-policy window):
--   * workspace_id stays NULLABLE everywhere in this file. The NOT NULL
--     tightening and the DROP of the legacy user_id policy arms are
--     later, separately-gated steps — NOT done here.
--   * RLS predicate per user-facing table is:
--       membership arm:  public.is_workspace_member(workspace_id)
--                        (writes: has_workspace_role owner/admin/member —
--                        viewers are read-only)
--       legacy arm:      workspace_id IS NULL AND <the table's previous
--                        user-ownership predicate, verbatim in spirit>
--     A row is visible/writable when EITHER arm holds, so pre-tenancy
--     data keeps working for its owner while bound rows are governed by
--     workspace membership (membership removal revokes access at once).
--   * Composite FKs use MATCH SIMPLE (the PostgreSQL default): when
--     workspace_id is NULL the check is skipped, so unbound legacy rows
--     are not blocked. Once workspace_id is set, the referenced parent
--     MUST live in the same workspace — a row in workspace A can never
--     reference workspace B's account/automation/session.
--   * UNIQUE (workspace_id, id) targets carry the same caveat: UNIQUE
--     treats NULLs as distinct, so multiple NULL-workspace rows may
--     share the index — that is the intended transitional behaviour.
--   * Backfill NEVER guesses: a row is stamped only when its owning
--     instagram_accounts row is already bound to a workspace
--     (…000026). Unbound rows stay NULL.
--   * debug_events / job_queue / inbound_webhook_events / dm_rate_events
--     stay SERVICE-ROLE ONLY (no authenticated policies, unchanged).
--     Their workspace_id is for server-side scoping/audit: writers
--     resolve the workspace from the account BEFORE touching tenant
--     data (see saas/PHASE_16_TENANT_ISOLATION_MATRIX.md). debug_events
--     and job_queue have no account column to backfill from, so their
--     existing rows stay NULL by design.
--   * EXCLUDED as platform-level (no workspace_id): app_settings
--     (deployment singleton), profiles (identity), data_deletion_requests
--     (Meta compliance audit keyed by meta_user_id; its account link is
--     ON DELETE SET NULL by design so the record survives deletion).
--     The SaaS tables of …000024–…000029 already carry workspace_id.
--
-- Idempotency: ADD COLUMN / CREATE INDEX use IF NOT EXISTS; every
-- constraint addition is guarded by a pg_constraint existence check;
-- policies are DROP IF EXISTS + CREATE. Safe on empty tables and safe
-- to re-run.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── A. workspace_id columns + workspace-leading indexes ────────────────────
-- FK: REFERENCES public.workspaces(id) ON DELETE CASCADE — tenant data
-- dies with its workspace (mirrors the SaaS tables of …000024–…000029).
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_automations_workspace
  ON public.automations (workspace_id);

ALTER TABLE public.contacts
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_contacts_workspace
  ON public.contacts (workspace_id);

ALTER TABLE public.dm_jobs
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_jobs_workspace
  ON public.dm_jobs (workspace_id);

ALTER TABLE public.dm_sent_log
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_sent_log_workspace
  ON public.dm_sent_log (workspace_id);

ALTER TABLE public.automation_sessions
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_automation_sessions_workspace
  ON public.automation_sessions (workspace_id);

-- dm_logs owns no account/automation column: it inherits tenancy from
-- its parent automation_sessions row (backfill + composite FK below).
ALTER TABLE public.dm_logs
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_logs_workspace
  ON public.dm_logs (workspace_id);

ALTER TABLE public.recipient_opt_outs
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_recipient_opt_outs_workspace
  ON public.recipient_opt_outs (workspace_id);

-- Service-role-only tables: column exists for server-side scoping/audit.
ALTER TABLE public.debug_events
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_debug_events_workspace
  ON public.debug_events (workspace_id);

ALTER TABLE public.job_queue
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_job_queue_workspace
  ON public.job_queue (workspace_id);

ALTER TABLE public.inbound_webhook_events
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_inbound_webhook_events_workspace
  ON public.inbound_webhook_events (workspace_id);

ALTER TABLE public.dm_rate_events
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_rate_events_workspace
  ON public.dm_rate_events (workspace_id);

-- Follow-ups (…000008).
ALTER TABLE public.automation_follow_ups
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_follow_ups_workspace
  ON public.automation_follow_ups (workspace_id);

-- Comment-reply reservations (…000020).
ALTER TABLE public.comment_private_reply_reservations
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_comment_reservations_workspace
  ON public.comment_private_reply_reservations (workspace_id);

ALTER TABLE public.comment_public_reply_reservations
  ADD COLUMN IF NOT EXISTS workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_comment_pub_reservations_workspace
  ON public.comment_public_reply_reservations (workspace_id);

-- ── B. Backfill from the owning account's binding (idempotent) ─────────────
-- Each UPDATE touches only rows whose workspace_id IS NULL and whose
-- owning account is already bound. Unbound rows stay NULL — never
-- silently assigned on ambiguous evidence.
UPDATE public.automations t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.contacts t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.dm_jobs t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.dm_sent_log t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.automation_sessions t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

-- dm_logs inherits from its (just-backfilled) parent session.
UPDATE public.dm_logs t
  SET workspace_id = s.workspace_id
  FROM public.automation_sessions s
  WHERE s.id = t.session_id AND t.workspace_id IS NULL AND s.workspace_id IS NOT NULL;

UPDATE public.recipient_opt_outs t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.dm_rate_events t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.automation_follow_ups t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.comment_private_reply_reservations t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

UPDATE public.comment_public_reply_reservations t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.id = t.instagram_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

-- inbound_webhook_events keys accounts by IGSID TEXT (ig_account_id),
-- not by UUID: join on instagram_accounts.instagram_user_id.
UPDATE public.inbound_webhook_events t
  SET workspace_id = a.workspace_id
  FROM public.instagram_accounts a
  WHERE a.instagram_user_id = t.ig_account_id AND t.workspace_id IS NULL AND a.workspace_id IS NOT NULL;

-- debug_events / job_queue: NO backfill — neither table carries an
-- account column (debug_events has only user_id; job_queue only a JSONB
-- payload), so there is no trustworthy owning-account evidence. Their
-- rows stay NULL until Phase D writers stamp workspace_id explicitly.

-- ── C. Composite tenant-integrity constraints ──────────────────────────────
-- UNIQUE (workspace_id, id) targets for the composite FKs. A unique
-- INDEX is used (not ADD CONSTRAINT) so the statement is idempotent
-- via IF NOT EXISTS. NULL workspace_id rows are distinct under UNIQUE —
-- transitional semantics, see header.
CREATE UNIQUE INDEX IF NOT EXISTS uq_instagram_accounts_workspace_id_id
  ON public.instagram_accounts (workspace_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_automations_workspace_id_id
  ON public.automations (workspace_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_automation_sessions_workspace_id_id
  ON public.automation_sessions (workspace_id, id);

-- Deliberately NO composite FK on removed_hosted_table: its account/automation
-- links are ON DELETE SET NULL audit references by design (…000021);
-- a composite NO ACTION FK would fight that semantics. Its tenancy is
-- enforced by RLS + the (workspace_id, created_at) index instead.

-- ── D. RLS re-expression (dual-policy transition window) ───────────────────
-- Grants first (idempotent): policies only take effect where the role
-- holds the table privilege. …000016 already grants automations CRUD,
-- instagram_accounts SELECT/DELETE and SELECT on the read-only tables;
-- the grants below restate the set this file's policies need and widen
-- contacts to CRUD so its new write policies are effective (product
-- writes still flow through the service role; RLS gates every row).
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.automations TO authenticated;
GRANT SELECT, DELETE ON TABLE public.instagram_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.contacts TO authenticated;
GRANT SELECT ON TABLE public.dm_jobs, public.dm_sent_log,
  public.automation_sessions, public.dm_logs, public.recipient_opt_outs, public.automation_follow_ups,
  public.comment_private_reply_reservations,
  public.comment_public_reply_reservations TO authenticated;
GRANT ALL ON TABLE public.automations, public.contacts, public.dm_jobs,
  public.dm_sent_log, public.automation_sessions, public.dm_logs,
  public.recipient_opt_outs, public.debug_events,
  public.job_queue, public.inbound_webhook_events, public.dm_rate_events, public.automation_follow_ups,
  public.comment_private_reply_reservations,
  public.comment_public_reply_reservations TO service_role;

-- ── D1. automations (user_id + workspace_id) ──
DROP POLICY IF EXISTS "Users can view own automations" ON public.automations;
CREATE POLICY "Users can view own automations"
  ON public.automations FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));
DROP POLICY IF EXISTS "Users can insert own automations" ON public.automations;
CREATE POLICY "Users can insert own automations"
  ON public.automations FOR INSERT TO authenticated
  WITH CHECK (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
              OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));
DROP POLICY IF EXISTS "Users can update own automations" ON public.automations;
CREATE POLICY "Users can update own automations"
  ON public.automations FOR UPDATE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
         OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id))
  WITH CHECK (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
              OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));
DROP POLICY IF EXISTS "Users can delete own automations" ON public.automations;
CREATE POLICY "Users can delete own automations"
  ON public.automations FOR DELETE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
         OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));

-- ── D2. instagram_accounts (user_id + workspace_id; SELECT/DELETE only,
--        as before — connect/disconnect writes stay service-role) ──
DROP POLICY IF EXISTS "Users can view own instagram accounts" ON public.instagram_accounts;
CREATE POLICY "Users can view own instagram accounts"
  ON public.instagram_accounts FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));
DROP POLICY IF EXISTS "Users can delete own instagram accounts" ON public.instagram_accounts;
CREATE POLICY "Users can delete own instagram accounts"
  ON public.instagram_accounts FOR DELETE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
         OR (workspace_id IS NULL AND (SELECT auth.uid()) = user_id));

-- ── D3. contacts (no user_id: legacy arm joins the owning account) ──
DROP POLICY IF EXISTS "Users can view own contacts" ON public.contacts;
CREATE POLICY "Users can view own contacts"
  ON public.contacts FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.instagram_accounts a
           WHERE a.id = contacts.instagram_account_id AND a.user_id = (SELECT auth.uid()))));
DROP POLICY IF EXISTS "Users can insert own contacts" ON public.contacts;
CREATE POLICY "Users can insert own contacts"
  ON public.contacts FOR INSERT TO authenticated
  WITH CHECK (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
              OR (workspace_id IS NULL AND EXISTS (
                SELECT 1 FROM public.instagram_accounts a
                WHERE a.id = contacts.instagram_account_id AND a.user_id = (SELECT auth.uid()))));
DROP POLICY IF EXISTS "Users can update own contacts" ON public.contacts;
CREATE POLICY "Users can update own contacts"
  ON public.contacts FOR UPDATE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.instagram_accounts a
           WHERE a.id = contacts.instagram_account_id AND a.user_id = (SELECT auth.uid()))))
  WITH CHECK (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
              OR (workspace_id IS NULL AND EXISTS (
                SELECT 1 FROM public.instagram_accounts a
                WHERE a.id = contacts.instagram_account_id AND a.user_id = (SELECT auth.uid()))));
DROP POLICY IF EXISTS "Users can delete own contacts" ON public.contacts;
CREATE POLICY "Users can delete own contacts"
  ON public.contacts FOR DELETE TO authenticated
  USING (public.has_workspace_role(workspace_id, ARRAY['owner','admin','member']::public.workspace_role[])
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.instagram_accounts a
           WHERE a.id = contacts.instagram_account_id AND a.user_id = (SELECT auth.uid()))));

-- ── D4. Read-only engine/audit tables (SELECT only, as before): the
--        membership arm reads the row's own workspace_id; the legacy
--        arm keeps the pre-tenancy parent-ownership EXISTS join. ──
DROP POLICY IF EXISTS "Users can view own dm jobs" ON public.dm_jobs;
CREATE POLICY "Users can view own dm jobs"
  ON public.dm_jobs FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = dm_jobs.automation_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own dm sent log" ON public.dm_sent_log;
CREATE POLICY "Users can view own dm sent log"
  ON public.dm_sent_log FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = dm_sent_log.automation_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own automation sessions" ON public.automation_sessions;
CREATE POLICY "Users can view own automation sessions"
  ON public.automation_sessions FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = automation_sessions.automation_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own dm logs" ON public.dm_logs;
CREATE POLICY "Users can view own dm logs"
  ON public.dm_logs FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND session_id IN (
           SELECT s.id FROM public.automation_sessions s
           JOIN public.automations a ON a.id = s.automation_id
           WHERE a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own recipient opt outs" ON public.recipient_opt_outs;
CREATE POLICY "Users can view own recipient opt outs"
  ON public.recipient_opt_outs FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.instagram_accounts a
           WHERE a.id = recipient_opt_outs.instagram_account_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own follow ups" ON public.automation_follow_ups;
CREATE POLICY "Users can view own follow ups"
  ON public.automation_follow_ups FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = automation_follow_ups.automation_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own comment reservations" ON public.comment_private_reply_reservations;
CREATE POLICY "Users can view own comment reservations"
  ON public.comment_private_reply_reservations FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = comment_private_reply_reservations.automation_id AND a.user_id = (SELECT auth.uid()))));

DROP POLICY IF EXISTS "Users can view own comment public reservations" ON public.comment_public_reply_reservations;
CREATE POLICY "Users can view own comment public reservations"
  ON public.comment_public_reply_reservations FOR SELECT TO authenticated
  USING (public.is_workspace_member(workspace_id)
         OR (workspace_id IS NULL AND EXISTS (
           SELECT 1 FROM public.automations a
           WHERE a.id = comment_public_reply_reservations.automation_id AND a.user_id = (SELECT auth.uid()))));

-- ── D7. Service-role-only tables — intentionally NO policy changes ──
-- debug_events, job_queue, inbound_webhook_events, dm_rate_events and
-- removed_hosted_table keep RLS enabled with no authenticated
-- policies. workspace_id on them exists solely so server-side code can
-- scope/filter by workspace; it grants clients nothing.

-- ============================================================
-- 20260730000033_card_images_workspace_policies.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Phase D2 / Programme 16 (productization COPY ONLY) — card-images
-- storage: workspace-prefix policies alongside the user-folder policies.
--
-- *** COPY-ONLY PRODUCTIZATION ARTIFACT — NOT part of the frozen
-- candidate's approved production apply-list. That list is UNCHANGED:
-- 000021 required; 000002/000003 conditional; 000022/000023
-- candidate-only; …000024–…000032 are copy-only artifacts.
-- This file (…000033) is likewise NOT on the frozen apply-list and must
-- never be applied to production under the release gates. ***
--
-- TRANSITION MODEL (dual-prefix window):
--   The ONLY live write path (processCardImages() in
--   src/hooks/useAutomations.ts) writes `<auth-user-id>/<file>` and is
--   governed by …000023's "Auth users … own card images" policies.
--   The SaaS build adds a second convention, `<workspace-id>/<file>`
--   (see src/lib/storage/cardImages.ts). PostgreSQL storage policies
--   are PERMISSIVE and OR together, so the workspace policies below are
--   purely ADDITIVE: a write is allowed when EITHER the legacy
--   user-folder rule OR a workspace rule holds. The …000023 policies
--   are NOT dropped or altered here — dropping them is a later,
--   separately-gated step after every writer has moved to workspace
--   prefixes. Until then both prefixes are valid by design.
--
-- WORKSPACE RULE (per verb):
--   The object's first folder segment must (a) parse as a UUID —
--   guarded by a strict UUID regex inside a CASE, so a non-UUID
--   segment yields a clean denial instead of a cast error — (b) name
--   an EXISTING public.workspaces row, and (c) satisfy the role check
--   against the caller's membership:
--     INSERT / UPDATE — has_workspace_role(seg, owner/admin/member)
--                       (viewers are read-only, per the Programme 16
--                       role table; mirrors …000032's write gating)
--     DELETE          — has_workspace_role(seg, owner/admin)
--                       (deletion is destructive; members cannot delete
--                       workspace card images)
--   SELECT is deliberately NOT touched: the bucket is public-read by
--   design ("Public read card images", TO public, since …000001)
--   because Meta fetches card-image URLs server-side. A workspace
--   SELECT policy would be redundant next to the public one.
--   service_role bypasses RLS entirely and is unaffected, as before.
--
-- COLUMN QUALIFICATION (load-bearing): every foldername() call below
-- is written storage.foldername(objects.name), NEVER bare `name`.
-- Inside the EXISTS subquery an unqualified `name` resolves to
-- public.workspaces.name (the workspace's display name) instead of
-- the storage object's path — foldername('WS-A')[1] is NULL, the
-- EXISTS would silently never hold, and every workspace write would
-- be denied. The Phase D rehearsal caught exactly this; the
-- qualification is what makes the policies function.
--
-- Re-runnable: every statement is DROP POLICY IF EXISTS + CREATE POLICY.
-- FILE ONLY — never applied by the productization work.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── 1. INSERT: workspace members (owner/admin/member) may upload under ────
-- ── their workspace's prefix ───────────────────────────────────────────────
DROP POLICY IF EXISTS card_images_insert_workspace_member ON storage.objects;

CREATE POLICY card_images_insert_workspace_member
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'card-images'
    AND CASE
      WHEN (storage.foldername(objects.name))[1] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      THEN EXISTS (
             SELECT 1 FROM public.workspaces w
             WHERE w.id = ((storage.foldername(objects.name))[1])::uuid
           )
           AND public.has_workspace_role(
                 ((storage.foldername(objects.name))[1])::uuid,
                 ARRAY['owner','admin','member']::public.workspace_role[]
               )
      ELSE false
    END
  );

-- ── 2. UPDATE: same writable-role rule (USING + WITH CHECK, so an update ───
-- ── can neither touch another workspace's object nor move an object into ───
-- ── a workspace the caller cannot write to) ────────────────────────────────
DROP POLICY IF EXISTS card_images_update_workspace_member ON storage.objects;

CREATE POLICY card_images_update_workspace_member
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'card-images'
    AND CASE
      WHEN (storage.foldername(objects.name))[1] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      THEN EXISTS (
             SELECT 1 FROM public.workspaces w
             WHERE w.id = ((storage.foldername(objects.name))[1])::uuid
           )
           AND public.has_workspace_role(
                 ((storage.foldername(objects.name))[1])::uuid,
                 ARRAY['owner','admin','member']::public.workspace_role[]
               )
      ELSE false
    END
  )
  WITH CHECK (
    bucket_id = 'card-images'
    AND CASE
      WHEN (storage.foldername(objects.name))[1] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      THEN EXISTS (
             SELECT 1 FROM public.workspaces w
             WHERE w.id = ((storage.foldername(objects.name))[1])::uuid
           )
           AND public.has_workspace_role(
                 ((storage.foldername(objects.name))[1])::uuid,
                 ARRAY['owner','admin','member']::public.workspace_role[]
               )
      ELSE false
    END
  );

-- ── 3. DELETE: workspace owner/admin only ───────────────────────────────────
DROP POLICY IF EXISTS card_images_delete_workspace_admin ON storage.objects;

CREATE POLICY card_images_delete_workspace_admin
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'card-images'
    AND CASE
      WHEN (storage.foldername(objects.name))[1] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      THEN EXISTS (
             SELECT 1 FROM public.workspaces w
             WHERE w.id = ((storage.foldername(objects.name))[1])::uuid
           )
           AND public.has_workspace_role(
                 ((storage.foldername(objects.name))[1])::uuid,
                 ARRAY['owner','admin']::public.workspace_role[]
               )
      ELSE false
    END
  );

-- ============================================================
-- 20261112000001_add_dm_opening_message_variations.sql
-- ============================================================
-- Restore the opening-message variations column.
--
-- The a091ade builder (Oct 2026) wrote dm_opening_message_variations, but
-- the 985ed5c redesign dropped the field from the API and the editor, so
-- the column was never added to migrations here. This migration is
-- idempotent: safe to apply whether or not the column already exists in
-- the live database (it may, from the a091ade-era API inserts).
--
-- DEPLOY GATE: apply this migration to the live Supabase database BEFORE
-- deploying code that selects/inserts this column, or GET/POST /api/automations
-- will fail with an unknown-column error.
alter table public.automations
  add column if not exists dm_opening_message_variations text[] not null default '{}';

-- Backfill: automations created while the editor had no variations UI get
-- their single opening message as variation 1, so the engine's random pick
-- and the editor's Variation tabs both have something to show.
update public.automations
  set dm_opening_message_variations = array[dm_opening_message]
  where dm_opening_message <> ''
    and (dm_opening_message_variations is null or dm_opening_message_variations = '{}');

-- ============================================================
-- 20261115000001_preserve_automations_on_disconnect.sql
-- ============================================================
-- Preserve automations on Instagram disconnect (owner decision 2026-11-15).
--
-- Before this change, disconnecting an Instagram account deleted the
-- instagram_accounts row, and the FK ON DELETE CASCADE wiped every
-- automation (plus jobs, logs and sessions) attached to it. The owner
-- had to disconnect @example.creator to fix a dead Meta token
-- (OAuthException 190) and would have lost 4 live automations.
--
-- After this change, disconnect is a SOFT disconnect: the account row
-- stays (is_active=false, disconnected_at set) and its automations are
-- auto-paused, not deleted. Reconnecting the SAME Instagram account
-- (matched by instagram_user_id, which is globally unique) reactivates
-- exactly the automations the disconnect paused. Automations the user
-- had paused manually keep paused_by_disconnect=false and stay paused
-- after a reconnect.
--
-- This migration is additive only: two new columns, no data deleted,
-- no constraint changed. Idempotent (IF NOT EXISTS).
--
-- DEPLOY GATE: apply this migration to the live Supabase database BEFORE
-- deploying code that selects/updates these columns, or the disconnect
-- and reconnect paths will fail with an unknown-column error.

alter table public.automations
  add column if not exists paused_by_disconnect boolean not null default false;

comment on column public.automations.paused_by_disconnect is
  'True when the automation was auto-paused by an Instagram disconnect (2026-11-15 preserve-on-disconnect). Reconnecting the same IG account reactivates exactly these automations; manually-paused automations keep this false.';

alter table public.instagram_accounts
  add column if not exists disconnected_at timestamptz;

comment on column public.instagram_accounts.disconnected_at is
  'When the account was soft-disconnected. The row is kept so its automations survive; a reconnect clears this.';

-- ============================================================
-- 20261117000001_six_features_english_ui.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Six-feature batch + English-only UI sweep (owner decisions 2026-11-17).
--
--   1. Story Mention trigger: 'story_mention' on the automation_type enum.
--   2. Lead form capture: lead_submissions + pending_lead_captures tables.
--   3. Link click tracking: tracked_links + link_clicks tables.
--   4. AI reply language: automations.ai_reply_language ('en' | 'hinglish').
--   5. dm_jobs.trigger_type CHECK extended: 'reel_dm' was never in the
--      list, so every reel_dm job's dm_jobs upsert has been failing the
--      CHECK (swallowed as a warning in markJobStatus) since reel_dm
--      shipped; 'story_mention' joins it here.
--
-- Additive only, idempotent (IF NOT EXISTS throughout). No data deleted,
-- no constraint narrowed.
--
-- DEPLOY GATE: apply this migration to the live Supabase database BEFORE
-- deploying code that reads/writes these tables/columns, or the
-- story-mention create, lead capture, and link-click paths will fail
-- with unknown-column / unknown-table errors.
-- ═══════════════════════════════════════════════════════════════════════════

-- 1. Story Mention trigger type -------------------------------------------
ALTER TYPE public.automation_type ADD VALUE IF NOT EXISTS 'story_mention';

-- 2. dm_jobs trigger_type CHECK: add 'reel_dm' + 'story_mention' ----------
-- The CHECK was created inline in the core schema, so its name is the
-- Postgres default ({table}_{column}_check); drop by definition match so
-- this stays idempotent on any database where it was already widened.
DO $$
DECLARE
  cname text;
BEGIN
  SELECT c.conname INTO cname
  FROM pg_constraint c
  JOIN pg_class t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'dm_jobs'
    AND c.contype = 'c'
    AND pg_get_constraintdef(c.oid) LIKE '%trigger_type%';
  IF cname IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.dm_jobs DROP CONSTRAINT %I', cname);
  END IF;
  ALTER TABLE public.dm_jobs
    ADD CONSTRAINT dm_jobs_trigger_type_check
    CHECK (trigger_type IN ('comment', 'dm', 'story_reply', 'dm_reply_followup', 'reel_dm', 'story_mention'));
END $$;

-- 3. AI reply language per automation --------------------------------------
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS ai_reply_language TEXT NOT NULL DEFAULT 'en';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.automations'::regclass
      AND conname = 'automations_ai_reply_language_check'
  ) THEN
    ALTER TABLE public.automations
      ADD CONSTRAINT automations_ai_reply_language_check
      CHECK (ai_reply_language IN ('en', 'hinglish'));
  END IF;
END $$;

COMMENT ON COLUMN public.automations.ai_reply_language IS
  'Language for AI-generated drafts/replies on this automation: en (English) or hinglish (Hindi in Roman script). UI labels stay English either way.';

-- 4. Link click tracking ----------------------------------------------------
CREATE TABLE IF NOT EXISTS public.tracked_links (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  code                  TEXT        NOT NULL UNIQUE,
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  destination_url       TEXT        NOT NULL,
  click_count           INTEGER     NOT NULL DEFAULT 0,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_tracked_links_automation_url
  ON public.tracked_links (automation_id, destination_url);
CREATE INDEX IF NOT EXISTS idx_tracked_links_code
  ON public.tracked_links (code);
CREATE INDEX IF NOT EXISTS idx_tracked_links_automation
  ON public.tracked_links (automation_id);

ALTER TABLE public.tracked_links ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'tracked_links'
      AND policyname = 'Users can view own tracked links'
  ) THEN
    CREATE POLICY "Users can view own tracked links"
      ON public.tracked_links FOR SELECT
      USING (automation_id IN (SELECT id FROM public.automations WHERE user_id = auth.uid()));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.link_clicks (
  id              UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  tracked_link_id UUID        NOT NULL REFERENCES public.tracked_links(id) ON DELETE CASCADE,
  clicked_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  user_agent      TEXT
);

CREATE INDEX IF NOT EXISTS idx_link_clicks_link
  ON public.link_clicks (tracked_link_id, clicked_at DESC);

-- Atomic click counter (mirrors increment_automation_dms_sent).
CREATE OR REPLACE FUNCTION public.increment_tracked_link_clicks(p_tracked_link_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.tracked_links SET click_count = click_count + 1 WHERE id = p_tracked_link_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_tracked_link_clicks(UUID) TO service_role;

ALTER TABLE public.link_clicks ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'link_clicks'
      AND policyname = 'Users can view own link clicks'
  ) THEN
    CREATE POLICY "Users can view own link clicks"
      ON public.link_clicks FOR SELECT
      USING (tracked_link_id IN (
        SELECT id FROM public.tracked_links
        WHERE automation_id IN (SELECT id FROM public.automations WHERE user_id = auth.uid())
      ));
  END IF;
END $$;

-- 5. Lead form capture -------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.lead_submissions (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  audience_ig_user_id   TEXT        NOT NULL,
  username              TEXT,
  field                 TEXT        NOT NULL CHECK (field IN ('email', 'phone')),
  value                 TEXT        NOT NULL,
  submitted_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_lead_submissions_automation
  ON public.lead_submissions (automation_id, submitted_at DESC);
CREATE INDEX IF NOT EXISTS idx_lead_submissions_account
  ON public.lead_submissions (instagram_account_id, submitted_at DESC);

ALTER TABLE public.lead_submissions ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'lead_submissions'
      AND policyname = 'Users can view own lead submissions'
  ) THEN
    CREATE POLICY "Users can view own lead submissions"
      ON public.lead_submissions FOR SELECT
      USING (automation_id IN (SELECT id FROM public.automations WHERE user_id = auth.uid()));
  END IF;
END $$;

-- One pending ask per (automation, audience member): a lead-form ask is
-- answered by the audience member's next free-text DM; the row is deleted
-- once the answer is captured (or expires after 24h, Meta's DM window).
CREATE TABLE IF NOT EXISTS public.pending_lead_captures (
  id                    UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  automation_id         UUID        NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
  instagram_account_id  UUID        NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
  audience_ig_user_id   TEXT        NOT NULL,
  fields                TEXT[]      NOT NULL DEFAULT ARRAY['email'],
  response_id           TEXT,
  asked_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  expires_at            TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '24 hours'),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_pending_lead_captures_user
  ON public.pending_lead_captures (automation_id, audience_ig_user_id);
CREATE INDEX IF NOT EXISTS idx_pending_lead_captures_audience
  ON public.pending_lead_captures (instagram_account_id, audience_ig_user_id, expires_at);

ALTER TABLE public.pending_lead_captures ENABLE ROW LEVEL SECURITY;

-- ============================================================
-- 20261119000001_facebook_page_automation.sql
-- ============================================================
-- ═══════════════════════════════════════════════════════════════════════════
-- Facebook Page automation (owner decision 2026-11-19).
--
-- Mirrors the Instagram system for Facebook Pages, via Meta's official
-- Graph API (Pages only — personal profiles and Groups have no
-- automation path). Core mechanic: comment on a Page post → ONE private
-- Messenger reply per comment (7-day window) + optional public reply;
-- Messenger DMs to the Page → keyword / any-message auto-reply inside
-- the 24-hour standard messaging window.
--
-- DATA MODEL (least-invasive fit): the `automations` table is REUSED.
-- A `channel` discriminator ('instagram' | 'facebook') plus a nullable
-- `facebook_page_id` tell the two channels apart, and
-- `instagram_account_id` becomes nullable. New enum values
-- 'fb_comment_dm' / 'fb_dm_reply' keep every existing Instagram query
-- (which filters on type) exactly correct — no IG row can ever match a
-- Facebook query and vice versa. A separate facebook_automations table
-- was rejected: it would duplicate every automation column and force
-- the UI, API and engine to merge two tables for every list/send.
--
-- Additive only, idempotent (IF NOT EXISTS throughout). No data deleted,
-- no constraint narrowed. Instagram rows are untouched: channel defaults
-- to 'instagram' and the XOR check below holds for every existing row
-- (instagram_account_id set, facebook_page_id NULL).
--
-- DEPLOY GATE: apply this migration to the live Supabase database BEFORE
-- deploying code that reads/writes facebook_pages / fb_* automation
-- types, or Page connect + FB automation create will fail with
-- unknown-table / unknown-enum-value errors.
-- ═══════════════════════════════════════════════════════════════════════════

-- 1. Facebook Pages (mirrors instagram_accounts, minus Traffic Guard) -----
CREATE TABLE IF NOT EXISTS public.facebook_pages (
  id                      UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id                 UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  workspace_id            UUID        REFERENCES public.workspaces(id) ON DELETE CASCADE,
  connected_by_user_id    UUID        REFERENCES public.profiles(id) ON DELETE SET NULL,

  facebook_page_id        TEXT        NOT NULL,  -- Meta Page ID (entry.id on webhooks)
  name                    TEXT        NOT NULL,  -- Page display name
  username                TEXT,                  -- Page vanity username, when set
  profile_picture_url     TEXT,

  -- AES-256-GCM encrypted. Format: iv_hex:ciphertext_hex:authtag_hex. NEVER logged.
  -- Page access tokens obtained via a long-lived user token do not expire;
  -- token_expires_at stays NULL for those (mirrors IG's nullable expiry).
  access_token_encrypted  TEXT        NOT NULL,
  token_expires_at        TIMESTAMPTZ,

  is_active               BOOLEAN     NOT NULL DEFAULT true,

  -- Soft-disconnect (mirrors the 2026-11-15 preserve-on-disconnect
  -- contract): disconnecting pauses automations, never deletes them.
  disconnected_at         TIMESTAMPTZ,

  -- Safety circuit breaker: when Meta returns a policy/spam block for
  -- this Page, the engine pauses all sends until this timestamp.
  paused_until            TIMESTAMPTZ,
  pause_reason            TEXT,

  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- One Page belongs to exactly one user on this instance (mirrors the
-- global UNIQUE on instagram_accounts.instagram_user_id).
CREATE UNIQUE INDEX IF NOT EXISTS uq_facebook_pages_page_id
  ON public.facebook_pages (facebook_page_id);
CREATE INDEX IF NOT EXISTS idx_facebook_pages_user_id
  ON public.facebook_pages (user_id);
CREATE INDEX IF NOT EXISTS idx_facebook_pages_is_active
  ON public.facebook_pages (is_active) WHERE is_active = true;
CREATE INDEX IF NOT EXISTS idx_facebook_pages_workspace
  ON public.facebook_pages (workspace_id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger WHERE tgname = 'facebook_pages_updated_at'
  ) THEN
    CREATE TRIGGER facebook_pages_updated_at
      BEFORE UPDATE ON public.facebook_pages
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;
END $$;

ALTER TABLE public.facebook_pages ENABLE ROW LEVEL SECURITY;

-- 2. Automations: channel discriminator + Facebook page link ----------------
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS channel TEXT NOT NULL DEFAULT 'instagram';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.automations'::regclass
      AND conname = 'automations_channel_check'
  ) THEN
    ALTER TABLE public.automations
      ADD CONSTRAINT automations_channel_check
      CHECK (channel IN ('instagram', 'facebook'));
  END IF;
END $$;

ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;

-- Exactly one of the two account links is set (XOR). Every pre-existing
-- Instagram row satisfies this (instagram_account_id set, facebook_page_id NULL).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.automations'::regclass
      AND conname = 'automations_account_link_check'
  ) THEN
    ALTER TABLE public.automations
      ADD CONSTRAINT automations_account_link_check
      CHECK ((instagram_account_id IS NULL) <> (facebook_page_id IS NULL));
  END IF;
END $$;

ALTER TABLE public.automations ALTER COLUMN instagram_account_id DROP NOT NULL;

CREATE INDEX IF NOT EXISTS idx_automations_facebook_page
  ON public.automations (facebook_page_id);
CREATE INDEX IF NOT EXISTS idx_automations_channel
  ON public.automations (channel);

ALTER TYPE public.automation_type ADD VALUE IF NOT EXISTS 'fb_comment_dm';
ALTER TYPE public.automation_type ADD VALUE IF NOT EXISTS 'fb_dm_reply';

-- 3. Job / dedupe / session tables: the account link becomes channel-aware --
-- dm_sent_log: per-(automation, comment) dedupe is what enforces Meta's
-- "one private reply per comment" rule for Facebook (no per-user dedupe
-- on FB: a second comment by the same person CAN still trigger).
ALTER TABLE public.dm_sent_log ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.dm_sent_log
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_sent_log_facebook_page
  ON public.dm_sent_log (facebook_page_id);

ALTER TABLE public.dm_jobs ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.dm_jobs
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_jobs_facebook_page
  ON public.dm_jobs (facebook_page_id);

ALTER TABLE public.automation_sessions ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.automation_sessions
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_automation_sessions_facebook_page
  ON public.automation_sessions (facebook_page_id);

-- 4. Per-Page rate limiter (mirrors check_and_record_dm_rate_limit) --------
-- dm_rate_events.instagram_account_id has a NOT NULL FK to
-- instagram_accounts, so a Facebook Page id cannot reuse that bucket.
ALTER TABLE public.dm_rate_events ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.dm_rate_events
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_dm_rate_events_fb_window
  ON public.dm_rate_events (facebook_page_id, sent_at DESC);

-- 180 sends/hour rolling window per Page (same 20-send buffer under
-- Meta's 200/hour as the Instagram limiter; the private-reply allowance
-- is separately 750/hour per Page).
CREATE OR REPLACE FUNCTION public.check_and_record_fb_dm_rate_limit(
  p_page_id UUID,
  p_limit   INTEGER DEFAULT 180
)
RETURNS TABLE (allowed BOOLEAN, current_count INTEGER, retry_after_seconds INTEGER)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_count  INTEGER;
  v_oldest TIMESTAMPTZ;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext(p_page_id::text));

  DELETE FROM public.dm_rate_events
  WHERE facebook_page_id = p_page_id AND sent_at < NOW() - INTERVAL '1 hour';

  SELECT COUNT(*) INTO v_count
  FROM public.dm_rate_events
  WHERE facebook_page_id = p_page_id AND sent_at > NOW() - INTERVAL '1 hour';

  IF v_count >= p_limit THEN
    SELECT MIN(sent_at) INTO v_oldest
    FROM public.dm_rate_events
    WHERE facebook_page_id = p_page_id AND sent_at > NOW() - INTERVAL '1 hour';

    RETURN QUERY SELECT
      false,
      v_count,
      GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_oldest + INTERVAL '1 hour' - NOW())))::INTEGER + 1);
    RETURN;
  END IF;

  INSERT INTO public.dm_rate_events (facebook_page_id) VALUES (p_page_id);

  RETURN QUERY SELECT true, v_count + 1, 0;
END;
$$;

GRANT EXECUTE ON FUNCTION public.check_and_record_fb_dm_rate_limit(UUID, INTEGER) TO service_role;

-- 5. Contacts: Facebook commenters / messengers land in the same table -----
ALTER TABLE public.contacts ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.contacts
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_contacts_facebook_page
  ON public.contacts (facebook_page_id);

-- One row per unique (Page, audience member) — mirrors
-- uq_contacts_account_audience. (Postgres treats NULLs as distinct, so
-- the Instagram unique index can never dedupe Facebook rows.)
CREATE UNIQUE INDEX IF NOT EXISTS uq_contacts_fb_page_audience
  ON public.contacts (facebook_page_id, audience_ig_user_id);

-- Users see contacts captured by their own connected Pages (permissive
-- SELECT policies OR together, so the Instagram policy above still
-- applies unchanged to IG rows).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'contacts'
      AND policyname = 'Users can view own facebook contacts'
  ) THEN
    CREATE POLICY "Users can view own facebook contacts"
      ON public.contacts FOR SELECT
      USING (
        facebook_page_id IN (
          SELECT id FROM public.facebook_pages WHERE user_id = auth.uid()
        )
      );
  END IF;
END $$;

-- Facebook twin of record_contact_interaction (atomic upsert + counter).
CREATE OR REPLACE FUNCTION public.record_fb_contact_interaction(
  p_page_id       UUID,
  p_audience_id   TEXT,
  p_username      TEXT,
  p_trigger_type  TEXT,
  p_automation_id UUID
)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.contacts (
    facebook_page_id, audience_ig_user_id, username,
    last_trigger_type, last_automation_id
  )
  VALUES (p_page_id, p_audience_id, NULLIF(TRIM(p_username), ''), p_trigger_type, p_automation_id)
  ON CONFLICT (facebook_page_id, audience_ig_user_id) DO UPDATE SET
    last_interaction_at = NOW(),
    last_trigger_type   = EXCLUDED.last_trigger_type,
    last_automation_id  = COALESCE(EXCLUDED.last_automation_id, contacts.last_automation_id),
    username            = COALESCE(EXCLUDED.username, contacts.username),
    total_triggers      = contacts.total_triggers + 1;
END;
$$;

GRANT EXECUTE ON FUNCTION public.record_fb_contact_interaction(UUID, TEXT, TEXT, TEXT, UUID) TO service_role;

-- Facebook twin of update_contact_profile (username enrichment from the
-- Messenger profile API; follows_business is not applicable — Facebook
-- has no "follows the Page" signal in the profile response, so it stays
-- untouched for FB rows).
CREATE OR REPLACE FUNCTION public.update_fb_contact_profile(
  p_page_id     UUID,
  p_audience_id TEXT,
  p_username    TEXT
)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.contacts SET
    username = COALESCE(NULLIF(TRIM(p_username), ''), username)
  WHERE facebook_page_id = p_page_id AND audience_ig_user_id = p_audience_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_fb_contact_profile(UUID, TEXT, TEXT) TO service_role;

-- 6. Opt-out suppression: Facebook recipients suppress per Page -----------
ALTER TABLE public.recipient_opt_outs ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.recipient_opt_outs
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_recipient_opt_outs_fb_lookup
  ON public.recipient_opt_outs (facebook_page_id, recipient_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fb_recipient_opt_out
  ON public.recipient_opt_outs (facebook_page_id, recipient_id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'recipient_opt_outs'
      AND policyname = 'Users can view own facebook recipient opt outs'
  ) THEN
    CREATE POLICY "Users can view own facebook recipient opt outs"
      ON public.recipient_opt_outs FOR SELECT
      TO authenticated
      USING (EXISTS (
        SELECT 1 FROM public.facebook_pages p
        WHERE p.id = recipient_opt_outs.facebook_page_id AND p.user_id = auth.uid()
      ));
  END IF;
END $$;

-- 7. dm_sent_log dedupe, channel-aware --------------------------------------
-- Instagram's "once per user per automation" guarantee lives in
-- uq_dm_sent_log_automation_user. Facebook deliberately does NOT have
-- it (a second comment by the same person CAN still trigger), so the
-- index becomes partial to Instagram rows only — every existing row
-- has facebook_page_id NULL, so IG semantics are byte-for-byte kept.
DROP INDEX IF EXISTS uq_dm_sent_log_automation_user;
CREATE UNIQUE INDEX IF NOT EXISTS uq_dm_sent_log_automation_user_ig
  ON public.dm_sent_log (automation_id, trigger_user_id)
  WHERE facebook_page_id IS NULL;

-- Cross-automation claim for Facebook's "one private reply per comment":
-- the FB job processor inserts the claim row BEFORE sending; a second
-- automation (or a retried job) hitting the same comment gets a
-- conflict and skips. The index is scoped to trigger_type = 'comment'
-- so Messenger DM claims (one row per automation per message, like
-- Instagram) are NOT blocked across automations. Comment ids are
-- channel-scoped (FB composite "{storyId}_{commentId}" vs IG bare ids),
-- so the partial index cannot collide with Instagram rows.
ALTER TABLE public.dm_sent_log
  ADD COLUMN IF NOT EXISTS trigger_type TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS uq_dm_sent_log_fb_event
  ON public.dm_sent_log (trigger_event_id)
  WHERE facebook_page_id IS NOT NULL AND trigger_type = 'comment';

-- 8. Link click tracking: tracked links can belong to a Page -----------------
-- tracked_links.instagram_account_id is NOT NULL FK to instagram_accounts,
-- so a Facebook Page id could never be stored there. Make the Instagram
-- link nullable and add the Facebook twin (one of the two is always set).
ALTER TABLE public.tracked_links ALTER COLUMN instagram_account_id DROP NOT NULL;
ALTER TABLE public.tracked_links
  ADD COLUMN IF NOT EXISTS facebook_page_id UUID REFERENCES public.facebook_pages(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_tracked_links_facebook_page
  ON public.tracked_links (facebook_page_id);

-- ============================================================
-- 20261124000001_separate_instagram_app_id.sql
-- ============================================================
-- Separate Instagram app ID (2026-11-24).
--
-- Instagram Business Login and Facebook Login need DIFFERENT app IDs,
-- but the site stored a single meta_app_id used by both OAuth flows:
--   * Instagram (instagram.com/oauth/authorize +
--     api.instagram.com/oauth/access_token) requires the INSTAGRAM app ID
--     (the ID under the Meta app's Instagram product, "API setup with
--     Instagram login").
--   * Facebook Login for Business requires the META app ID (App settings
--     -> Basic).
-- On 2026-11-19 the stored value was changed from the Instagram app ID
-- (1111111111111111) to the Meta app ID (1234567890123456) to fix the
-- Facebook connect, which silently broke the Instagram connect:
-- Instagram rejects the Meta app ID with "Invalid platform app".
--
-- This migration adds meta_instagram_app_id to both settings tables and
-- backfills the live value into app_settings (the effective source today:
-- platform_config id=1 is incomplete, so getMetaSettings falls back to
-- app_settings). The column is added to platform_config too so the
-- getMetaSettings precedence keeps working if that row ever becomes the
-- authoritative source. No other table, policy, or trigger changes.
-- Additive only; safe to re-run.

ALTER TABLE public.app_settings
  ADD COLUMN IF NOT EXISTS meta_instagram_app_id TEXT;

ALTER TABLE public.platform_config
  ADD COLUMN IF NOT EXISTS meta_instagram_app_id TEXT;

UPDATE public.app_settings
  SET meta_instagram_app_id = '1111111111111111'
  WHERE id = 1 AND meta_instagram_app_id IS NULL;

-- ============================================================
-- 20261127000001_add_save_contacts_to_profiles.sql
-- ============================================================
-- "Save contacts" toggle (owner request, 2026-11-27).
--
-- The Contacts page gets an ON/OFF switch for whether people who
-- trigger an automation are saved as contacts. The setting lives on
-- profiles (one row per user, auto-created by the handle_new_user
-- trigger), NOT NULL DEFAULT true so existing behaviour is unchanged
-- and no backfill is needed: ON means "save contacts", exactly as
-- the engine has always done. The engine reads it in
-- src/lib/automation/contacts.ts (shouldSaveContacts) and skips the
-- record_*_contact_interaction RPC when the owner turned it OFF.
-- DMs still send normally; only the contact capture is skipped.
-- Must be applied to the STAGING DB via the Supabase dashboard SQL
-- editor (same route as the 2026-11-27 migrations).

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS save_contacts BOOLEAN NOT NULL DEFAULT true;
-- ============================================================
-- Account/automation pause flags (manual pause; checked by the
-- webhook handler and job processors before any send).
-- ============================================================
ALTER TABLE public.instagram_accounts
  ADD COLUMN IF NOT EXISTS traffic_guard_paused BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS is_traffic_guard_paused BOOLEAN NOT NULL DEFAULT false;
