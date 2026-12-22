-- Song Mechanic: Band Setlist Network, Audition/Sub Gap Checker & Studio Demand Engine
-- Full v1 Backend-Ready Relational Schema (PostgreSQL / Supabase / SQLite-compatible types noted)
-- Matches client-side engine (`band_network_core.js` + `demand_greenlight_core.js`) 1:1.

-- 1. Canonical Songs (1,284+ unique title-artist pairs decoupled from Band vs Solo arrangements)
CREATE TABLE songs (
  id                TEXT PRIMARY KEY,              -- UUID or stable canonical key
  title             TEXT NOT NULL,
  artist            TEXT NOT NULL,
  norm_title        TEXT NOT NULL,                 -- NFKC, lowercase, remaster/feat stripped
  norm_artist       TEXT NOT NULL,
  release_year      INTEGER,                       -- Used for longevity score H
  canonical_status  TEXT NOT NULL DEFAULT 'provisional' CHECK (canonical_status IN ('canon', 'provisional', 'merged', 'rejected')),
  merged_into_id    TEXT REFERENCES songs(id),     -- Reversible merge pointer
  license_status    TEXT NOT NULL DEFAULT 'unknown' CHECK (license_status IN ('clear', 'amber', 'blocked', 'unknown')),
  est_license_usd   INTEGER NOT NULL DEFAULT 0,
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX idx_songs_norm_pair ON songs(norm_title, norm_artist) WHERE canonical_status IN ('canon', 'provisional');

-- 2. Arrangements (Band 1000 + Solo 600 + Provisional Off-Canon Arrangements)
CREATE TABLE arrangements (
  id                TEXT PRIMARY KEY,              -- e.g. 'band-001', 'solo-001', or UUID
  song_id           TEXT NOT NULL REFERENCES songs(id),
  format            TEXT NOT NULL CHECK (format IN ('band', 'solo')),
  in_studio_canon   BOOLEAN NOT NULL DEFAULT FALSE,
  bpm               INTEGER,
  default_key       TEXT,
  overall_diff      INTEGER NOT NULL DEFAULT 3 CHECK (overall_diff BETWEEN 1 AND 5),
  diff_vocals       INTEGER NOT NULL DEFAULT 3 CHECK (diff_vocals BETWEEN 0 AND 5),
  diff_guitar       INTEGER NOT NULL DEFAULT 3 CHECK (diff_guitar BETWEEN 0 AND 5),
  diff_bass         INTEGER NOT NULL DEFAULT 0 CHECK (diff_bass BETWEEN 0 AND 5),
  diff_drums        INTEGER NOT NULL DEFAULT 0 CHECK (diff_drums BETWEEN 0 AND 5),
  diff_keys         INTEGER NOT NULL DEFAULT 0 CHECK (diff_keys BETWEEN 0 AND 5), -- 0 = absent part!
  has_horns         BOOLEAN NOT NULL DEFAULT FALSE,
  has_steel_roots   BOOLEAN NOT NULL DEFAULT FALSE,
  vocal_fit         TEXT NOT NULL DEFAULT 'Either' CHECK (vocal_fit IN ('Man', 'Woman', 'Either')),
  danceability      INTEGER NOT NULL DEFAULT 3 CHECK (danceability BETWEEN 1 AND 5),
  venues_json       TEXT NOT NULL DEFAULT '[]'
);

-- 3. Bands & Public Repertoire Profiles
CREATE TABLE bands (
  id                TEXT PRIMARY KEY,
  owner_user_id     TEXT NOT NULL,
  slug              TEXT NOT NULL UNIQUE,          -- Permanent shareable URL: /band/<slug>
  name              TEXT NOT NULL,
  city              TEXT NOT NULL,
  region            TEXT NOT NULL,                 -- State / Metro region for regional spread R
  primary_venue     TEXT NOT NULL,                 -- wedding, mitzvah, blues, jamband, country, dive60, upscale40, party2030, patio
  pay_tier          TEXT NOT NULL DEFAULT 'standard' CHECK (pay_tier IN ('wedding_mitzvah', 'corporate_upscale', 'standard', 'dive_patio')),
  verification      TEXT NOT NULL DEFAULT 'unverified' CHECK (verification IN ('unverified', 'email_verified', 'gig_verified')),
  contact_handle    TEXT,                          -- Free direct contact (defeats disintermediation resentment)
  bio               TEXT,
  updated_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 4. Band Setlists & Items (mixes Canon Arrangements + Provisional Off-Canon Songs)
CREATE TABLE setlists (
  id                TEXT PRIMARY KEY,
  band_id           TEXT NOT NULL REFERENCES bands(id) ON DELETE CASCADE,
  name              TEXT NOT NULL,
  version           INTEGER NOT NULL DEFAULT 1,
  visibility        TEXT NOT NULL DEFAULT 'public' CHECK (visibility IN ('public', 'unlisted', 'private')),
  updated_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE setlist_items (
  id                TEXT PRIMARY KEY,
  setlist_id        TEXT NOT NULL REFERENCES setlists(id) ON DELETE CASCADE,
  arrangement_id    TEXT NOT NULL REFERENCES arrangements(id),
  position          INTEGER NOT NULL,
  priority          TEXT NOT NULL DEFAULT 'core' CHECK (priority IN ('must_know', 'core', 'optional')),
  performance_key   TEXT,
  notes             TEXT,
  UNIQUE (setlist_id, arrangement_id)
);

-- 5. Audition & Emergency Sub Openings
CREATE TABLE openings (
  id                TEXT PRIMARY KEY,
  band_id           TEXT NOT NULL REFERENCES bands(id) ON DELETE CASCADE,
  setlist_id        TEXT NOT NULL REFERENCES setlists(id),
  opening_type      TEXT NOT NULL CHECK (opening_type IN ('audition', 'emergency_sub')),
  instrument        TEXT NOT NULL CHECK (instrument IN ('vocals', 'guitar', 'bass', 'drums', 'keys', 'solo')),
  requires_vocals   BOOLEAN NOT NULL DEFAULT FALSE,
  vocal_fit_needed  TEXT NOT NULL DEFAULT 'Either' CHECK (vocal_fit_needed IN ('Man', 'Woman', 'Either')),
  gig_date          DATE,                          -- Drives urgency multiplier U
  venue_name        TEXT,
  pay_usd           INTEGER,
  status            TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'filled', 'closed')),
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 6. Musicians, Known Repertoire & Song Mechanic Practice Loop
CREATE TABLE musicians (
  id                TEXT PRIMARY KEY,
  display_name      TEXT NOT NULL,
  city              TEXT,
  region            TEXT,
  primary_inst      TEXT NOT NULL DEFAULT 'guitar',
  skill_vocals      INTEGER NOT NULL DEFAULT 3 CHECK (skill_vocals BETWEEN 1 AND 5),
  skill_guitar      INTEGER NOT NULL DEFAULT 3 CHECK (skill_guitar BETWEEN 1 AND 5),
  skill_bass        INTEGER NOT NULL DEFAULT 2 CHECK (skill_bass BETWEEN 1 AND 5),
  skill_drums       INTEGER NOT NULL DEFAULT 2 CHECK (skill_drums BETWEEN 1 AND 5),
  skill_keys        INTEGER NOT NULL DEFAULT 2 CHECK (skill_keys BETWEEN 1 AND 5),
  vocal_fit         TEXT NOT NULL DEFAULT 'Either'
);

CREATE TABLE musician_repertoire (
  musician_id       TEXT NOT NULL REFERENCES musicians(id) ON DELETE CASCADE,
  arrangement_id    TEXT NOT NULL REFERENCES arrangements(id),
  state             TEXT NOT NULL DEFAULT 'Wishlist' CHECK (state IN ('Wishlist', 'Learning', 'Learned')),
  verified_mastery  BOOLEAN NOT NULL DEFAULT FALSE, -- Flips true when passed in Song Mechanic ear/chord engine
  updated_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (musician_id, arrangement_id)
);

-- 7. Fraud-Resistant Off-Canon Demand Ledger (1 vote per verified band per song per 180-day window)
CREATE TABLE off_canon_demand_events (
  id                TEXT PRIMARY KEY,
  song_id           TEXT NOT NULL REFERENCES songs(id),
  actor_type        TEXT NOT NULL CHECK (actor_type IN ('band_setlist', 'musician_gap_practice')),
  actor_id          TEXT NOT NULL,                 -- band_id or musician_id
  owner_fingerprint TEXT NOT NULL,                 -- Deduplicates multi-band single-owner spam!
  region            TEXT NOT NULL,
  venue_pay_tier    TEXT NOT NULL DEFAULT 'standard',
  verified          BOOLEAN NOT NULL DEFAULT FALSE,
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE (song_id, actor_type, owner_fingerprint)  -- Hard DB-level anti-spam constraint
);

-- REST API Contract (drop-in Supabase Edge Functions / Cloudflare Workers / Node Express):
-- POST /api/v1/bands                     -> create/update band profile + setlist (canonicalizes off-canon songs)
-- GET  /api/v1/bands/:slug               -> public Shareable Band Card + Setlist + Open Roles
-- GET  /api/v1/openings?region=&inst=    -> browse open auditions & emergency sub gigs
-- POST /api/v1/readiness                 -> compute exact Readiness %, Cram Plan & Multi-Band Optimizer
-- POST /api/v1/practice/events           -> Song Mechanic mastery sync (Wishlist -> Learning -> Learned)
-- GET  /api/v1/admin/studio-demand       -> ranked Off-Canon Studio Greenlight Queue + Break-Even ROI
-- POST /api/v1/admin/songs/merge         -> reversible fuzzy-match merge into canonical song ID
