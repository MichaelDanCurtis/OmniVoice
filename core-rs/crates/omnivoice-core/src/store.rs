use std::collections::HashMap;
use std::path::Path;
use std::sync::Mutex;

use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use thiserror::Error;
use uuid::Uuid;

#[derive(Debug, Error)]
pub enum StoreError {
    #[error("database error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("conversation not found: {0}")]
    NotFound(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TranscriptRecord {
    pub id: String,
    pub created_at: String,
    pub source: String,
    pub raw_text: String,
    pub cleaned_text: Option<String>,
    pub provider: Option<String>,
    pub style: Option<String>,
    pub audio_bytes: Option<i64>,
    pub sample_rate: Option<i64>,
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EngineEvent {
    pub id: String,
    pub created_at: String,
    pub event_type: String,
    pub message: String,
    pub level: String,
    pub detail: serde_json::Value,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationSessionRecord {
    pub id: String,
    pub title: String,
    pub started_at: String,
    pub ended_at: Option<String>,
    pub capture_mode: String,
    pub asr_provider: String,
    pub diarization_provider: String,
    pub external_processing_enabled: bool,
    pub source_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConversationSegmentRecord {
    pub id: String,
    pub session_id: String,
    pub speaker_id: String,
    pub speaker_display_name: String,
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    pub text: String,
    pub state: String,
    pub confidence: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConversationAssistCardRecord {
    pub id: String,
    pub session_id: String,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub source_references: Vec<String>,
    pub confidence: Option<f64>,
    pub status: String,
    pub created_at: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConversationDetail {
    pub session: ConversationSessionRecord,
    pub segments: Vec<ConversationSegmentRecord>,
    pub assist_cards: Vec<ConversationAssistCardRecord>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoryRecord {
    pub id: String,
    pub created_at: String,
    pub updated_at: String,
    pub category: String,
    pub content: String,
    pub tags: Vec<String>,
    pub source: String,
    pub importance: i64,
    pub recall_count: i64,
}

pub struct RuntimeStore {
    conn: Mutex<Connection>,
}

impl RuntimeStore {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, StoreError> {
        if let Some(parent) = path.as_ref().parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let conn = Connection::open(path)?;
        let store = Self {
            conn: Mutex::new(conn),
        };
        store.init_schema()?;
        Ok(store)
    }

    pub fn in_memory() -> Result<Self, StoreError> {
        let conn = Connection::open_in_memory()?;
        let store = Self {
            conn: Mutex::new(conn),
        };
        store.init_schema()?;
        Ok(store)
    }

    fn init_schema(&self) -> Result<(), StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        conn.execute_batch(
            r#"
            PRAGMA foreign_keys = ON;
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA busy_timeout = 5000;
            CREATE TABLE IF NOT EXISTS transcripts (
                id TEXT PRIMARY KEY,
                created_at TEXT NOT NULL,
                source TEXT NOT NULL,
                raw_text TEXT NOT NULL,
                cleaned_text TEXT,
                provider TEXT,
                style TEXT,
                audio_bytes INTEGER,
                sample_rate INTEGER,
                duration_ms INTEGER
            );
            CREATE TABLE IF NOT EXISTS events (
                id TEXT PRIMARY KEY,
                created_at TEXT NOT NULL,
                event_type TEXT NOT NULL,
                message TEXT NOT NULL,
                level TEXT NOT NULL,
                detail_json TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS conversations (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                started_at TEXT NOT NULL,
                ended_at TEXT,
                capture_mode TEXT NOT NULL,
                asr_provider TEXT NOT NULL,
                diarization_provider TEXT NOT NULL,
                external_processing_enabled INTEGER NOT NULL,
                source_ids_json TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS conversation_segments (
                id TEXT PRIMARY KEY,
                session_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                speaker_id TEXT NOT NULL,
                speaker_display_name TEXT NOT NULL,
                start_ms INTEGER NOT NULL,
                end_ms INTEGER,
                text TEXT NOT NULL,
                state TEXT NOT NULL,
                confidence REAL
            );
            CREATE TABLE IF NOT EXISTS conversation_assist_cards (
                id TEXT PRIMARY KEY,
                session_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                source_references_json TEXT NOT NULL,
                confidence REAL,
                status TEXT NOT NULL,
                created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS voice_settings_profiles (
                profile_id TEXT PRIMARY KEY,
                settings_json TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS memories (
                id TEXT PRIMARY KEY,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                category TEXT NOT NULL,
                content TEXT NOT NULL,
                normalized_content TEXT NOT NULL UNIQUE,
                tags_json TEXT NOT NULL,
                source TEXT NOT NULL,
                importance INTEGER NOT NULL DEFAULT 3,
                recall_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
                memory_id UNINDEXED,
                content,
                tags,
                category
            );
            CREATE INDEX IF NOT EXISTS idx_transcripts_created_at
                ON transcripts(created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_conv_segments_session_start
                ON conversation_segments(session_id, start_ms);
            CREATE INDEX IF NOT EXISTS idx_conv_assist_cards_session
                ON conversation_assist_cards(session_id);
            CREATE INDEX IF NOT EXISTS idx_memories_rank
                ON memories(importance DESC, updated_at DESC);
            "#,
        )?;
        Ok(())
    }

    /// Lightweight SQLite + filesystem-FD health probe used by `GET /health`.
    pub fn ping(&self) -> Result<(), StoreError> {
        let conn = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let _: i64 = conn.query_row("SELECT 1", [], |row| row.get(0))?;
        Ok(())
    }

    pub fn record_transcript(
        &self,
        source: &str,
        raw_text: &str,
        cleaned_text: Option<&str>,
        provider: Option<&str>,
        style: Option<&str>,
        audio_bytes: Option<i64>,
        sample_rate: Option<i64>,
        duration_ms: Option<i64>,
    ) -> Result<TranscriptRecord, StoreError> {
        let record = TranscriptRecord {
            id: Uuid::new_v4().to_string(),
            created_at: Utc::now().to_rfc3339(),
            source: source.to_string(),
            raw_text: raw_text.to_string(),
            cleaned_text: cleaned_text.map(ToString::to_string),
            provider: provider.map(ToString::to_string),
            style: style.map(ToString::to_string),
            audio_bytes,
            sample_rate,
            duration_ms,
        };
        let conn = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        conn.execute(
            "INSERT INTO transcripts (id, created_at, source, raw_text, cleaned_text, provider, style, audio_bytes, sample_rate, duration_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![
                record.id,
                record.created_at,
                record.source,
                record.raw_text,
                record.cleaned_text,
                record.provider,
                record.style,
                record.audio_bytes,
                record.sample_rate,
                record.duration_ms,
            ],
        )?;
        // Amortized retention cap (5,000 transcripts) so SQLite never grows unboundedly.
        static TRANSCRIPT_INSERT_COUNT: std::sync::atomic::AtomicUsize =
            std::sync::atomic::AtomicUsize::new(0);
        if TRANSCRIPT_INSERT_COUNT
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
            .is_multiple_of(100)
        {
            let _ = conn.execute(
                "DELETE FROM transcripts WHERE id NOT IN (SELECT id FROM transcripts ORDER BY created_at DESC, rowid DESC LIMIT 5000)",
                [],
            );
        }
        Ok(record)
    }

    pub fn list_transcripts(&self, limit: usize) -> Result<Vec<TranscriptRecord>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT id, created_at, source, raw_text, cleaned_text, provider, style, audio_bytes, sample_rate, duration_ms
             FROM transcripts ORDER BY created_at DESC, rowid DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map([limit as i64], |row| {
            Ok(TranscriptRecord {
                id: row.get(0)?,
                created_at: row.get(1)?,
                source: row.get(2)?,
                raw_text: row.get(3)?,
                cleaned_text: row.get(4)?,
                provider: row.get(5)?,
                style: row.get(6)?,
                audio_bytes: row.get(7)?,
                sample_rate: row.get(8)?,
                duration_ms: row.get(9)?,
            })
        })?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }

    pub fn record_event(
        &self,
        event_type: &str,
        message: &str,
        level: &str,
        detail: serde_json::Value,
    ) -> Result<EngineEvent, StoreError> {
        let event = EngineEvent {
            id: Uuid::new_v4().to_string(),
            created_at: Utc::now().to_rfc3339(),
            event_type: event_type.to_string(),
            message: message.to_string(),
            level: level.to_string(),
            detail,
        };
        let detail_json = serde_json::to_string(&event.detail).unwrap_or_else(|_| "{}".to_string());
        let conn = self.conn.lock().expect("store mutex poisoned");
        conn.execute(
            "INSERT INTO events (id, created_at, event_type, message, level, detail_json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![
                event.id,
                event.created_at,
                event.event_type,
                event.message,
                event.level,
                detail_json,
            ],
        )?;
        let _ = conn.execute(
            "DELETE FROM events WHERE rowid <= (SELECT rowid FROM events ORDER BY rowid DESC LIMIT 1 OFFSET 999)",
            [],
        );
        Ok(event)
    }

    pub fn list_events(&self, limit: usize) -> Result<Vec<EngineEvent>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT id, created_at, event_type, message, level, detail_json
             FROM events ORDER BY rowid DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map([limit as i64], |row| {
            let detail_json: String = row.get(5)?;
            let detail = serde_json::from_str(&detail_json).unwrap_or(serde_json::json!({}));
            Ok(EngineEvent {
                id: row.get(0)?,
                created_at: row.get(1)?,
                event_type: row.get(2)?,
                message: row.get(3)?,
                level: row.get(4)?,
                detail,
            })
        })?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }

    pub fn create_conversation(
        &self,
        title: &str,
        capture_mode: &str,
        asr_provider: &str,
        diarization_provider: &str,
        external_processing_enabled: bool,
        source_ids: Vec<String>,
    ) -> Result<ConversationSessionRecord, StoreError> {
        let session = ConversationSessionRecord {
            id: Uuid::new_v4().to_string(),
            title: title.to_string(),
            started_at: Utc::now().to_rfc3339(),
            ended_at: None,
            capture_mode: capture_mode.to_string(),
            asr_provider: asr_provider.to_string(),
            diarization_provider: diarization_provider.to_string(),
            external_processing_enabled,
            source_ids,
        };
        let source_ids_json =
            serde_json::to_string(&session.source_ids).unwrap_or_else(|_| "[]".to_string());
        let conn = self.conn.lock().expect("store mutex poisoned");
        conn.execute(
            "INSERT INTO conversations (id, title, started_at, ended_at, capture_mode, asr_provider, diarization_provider, external_processing_enabled, source_ids_json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                session.id,
                session.title,
                session.started_at,
                session.ended_at,
                session.capture_mode,
                session.asr_provider,
                session.diarization_provider,
                if session.external_processing_enabled { 1 } else { 0 },
                source_ids_json,
            ],
        )?;
        Ok(session)
    }

    pub fn list_conversations(&self, limit: usize) -> Result<Vec<ConversationSessionRecord>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT id, title, started_at, ended_at, capture_mode, asr_provider, diarization_provider, external_processing_enabled, source_ids_json
             FROM conversations ORDER BY rowid DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map([limit as i64], Self::map_conversation_row)?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }

    pub fn conversation_detail(&self, session_id: &str) -> Result<ConversationDetail, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let session = conn
            .query_row(
                "SELECT id, title, started_at, ended_at, capture_mode, asr_provider, diarization_provider, external_processing_enabled, source_ids_json
                 FROM conversations WHERE id = ?1",
                [session_id],
                Self::map_conversation_row,
            )
            .optional()?
            .ok_or_else(|| StoreError::NotFound(session_id.to_string()))?;

        let mut stmt = conn.prepare(
            "SELECT id, session_id, speaker_id, speaker_display_name, start_ms, end_ms, text, state, confidence
             FROM conversation_segments WHERE session_id = ?1 ORDER BY start_ms ASC, rowid ASC",
        )?;
        let segments = stmt
            .query_map([session_id], |row| {
                Ok(ConversationSegmentRecord {
                    id: row.get(0)?,
                    session_id: row.get(1)?,
                    speaker_id: row.get(2)?,
                    speaker_display_name: row.get(3)?,
                    start_ms: row.get(4)?,
                    end_ms: row.get(5)?,
                    text: row.get(6)?,
                    state: row.get(7)?,
                    confidence: row.get(8)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;

        let mut card_stmt = conn.prepare(
            "SELECT id, session_id, kind, title, body, source_references_json, confidence, status, created_at
             FROM conversation_assist_cards WHERE session_id = ?1 ORDER BY rowid ASC",
        )?;
        let assist_cards = card_stmt
            .query_map([session_id], |row| {
                let refs_json: String = row.get(5)?;
                let source_references = serde_json::from_str(&refs_json).unwrap_or_default();
                Ok(ConversationAssistCardRecord {
                    id: row.get(0)?,
                    session_id: row.get(1)?,
                    kind: row.get(2)?,
                    title: row.get(3)?,
                    body: row.get(4)?,
                    source_references,
                    confidence: row.get(6)?,
                    status: row.get(7)?,
                    created_at: row.get(8)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;

        Ok(ConversationDetail {
            session,
            segments,
            assist_cards,
        })
    }

    pub fn add_conversation_segment(
        &self,
        session_id: &str,
        speaker_id: &str,
        speaker_display_name: &str,
        start_ms: i64,
        end_ms: Option<i64>,
        text: &str,
        state: &str,
        confidence: Option<f64>,
    ) -> Result<ConversationSegmentRecord, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let exists: Option<String> = conn
            .query_row(
                "SELECT id FROM conversations WHERE id = ?1",
                [session_id],
                |row| row.get(0),
            )
            .optional()?;
        if exists.is_none() {
            return Err(StoreError::NotFound(session_id.to_string()));
        }

        let segment = ConversationSegmentRecord {
            id: Uuid::new_v4().to_string(),
            session_id: session_id.to_string(),
            speaker_id: speaker_id.to_string(),
            speaker_display_name: speaker_display_name.to_string(),
            start_ms,
            end_ms,
            text: text.to_string(),
            state: state.to_string(),
            confidence,
        };
        conn.execute(
            "INSERT INTO conversation_segments (id, session_id, speaker_id, speaker_display_name, start_ms, end_ms, text, state, confidence)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                segment.id,
                segment.session_id,
                segment.speaker_id,
                segment.speaker_display_name,
                segment.start_ms,
                segment.end_ms,
                segment.text,
                segment.state,
                segment.confidence,
            ],
        )?;
        Ok(segment)
    }

    pub fn stop_conversation(&self, session_id: &str) -> Result<ConversationSessionRecord, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let ended_at = Utc::now().to_rfc3339();
        let affected = conn.execute(
            "UPDATE conversations SET ended_at = COALESCE(ended_at, ?1) WHERE id = ?2",
            params![ended_at, session_id],
        )?;
        if affected == 0 {
            return Err(StoreError::NotFound(session_id.to_string()));
        }
        conn.query_row(
            "SELECT id, title, started_at, ended_at, capture_mode, asr_provider, diarization_provider, external_processing_enabled, source_ids_json
             FROM conversations WHERE id = ?1",
            [session_id],
            Self::map_conversation_row,
        )
        .map_err(StoreError::from)
    }

    pub fn update_conversation(
        &self,
        session_id: &str,
        title: Option<&str>,
        speaker_names: &HashMap<String, String>,
        segment_texts: &HashMap<String, String>,
    ) -> Result<ConversationDetail, StoreError> {
        {
            let conn = self.conn.lock().expect("store mutex poisoned");
            let exists: Option<String> = conn
                .query_row(
                    "SELECT id FROM conversations WHERE id = ?1",
                    [session_id],
                    |row| row.get(0),
                )
                .optional()?;
            if exists.is_none() {
                return Err(StoreError::NotFound(session_id.to_string()));
            }
            if let Some(new_title) = title.map(str::trim).filter(|t| !t.is_empty()) {
                conn.execute(
                    "UPDATE conversations SET title = ?1 WHERE id = ?2",
                    params![new_title, session_id],
                )?;
            }
            for (speaker_id, display_name) in speaker_names {
                conn.execute(
                    "UPDATE conversation_segments SET speaker_display_name = ?1 WHERE session_id = ?2 AND speaker_id = ?3",
                    params![display_name, session_id, speaker_id],
                )?;
            }
            for (segment_id, text) in segment_texts {
                let updated = conn.execute(
                    "UPDATE conversation_segments SET text = ?1 WHERE session_id = ?2 AND id = ?3",
                    params![text, session_id, segment_id],
                )?;
                if updated == 0 {
                    return Err(StoreError::NotFound(format!("segment {segment_id}")));
                }
            }
        }
        self.conversation_detail(session_id)
    }

    pub fn add_assist_card(
        &self,
        session_id: &str,
        kind: &str,
        title: &str,
        body: &str,
        source_references: Vec<String>,
        confidence: Option<f64>,
    ) -> Result<ConversationAssistCardRecord, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let exists: Option<String> = conn
            .query_row(
                "SELECT id FROM conversations WHERE id = ?1",
                [session_id],
                |row| row.get(0),
            )
            .optional()?;
        if exists.is_none() {
            return Err(StoreError::NotFound(session_id.to_string()));
        }

        let card = ConversationAssistCardRecord {
            id: Uuid::new_v4().to_string(),
            session_id: session_id.to_string(),
            kind: kind.to_string(),
            title: title.to_string(),
            body: body.to_string(),
            source_references,
            confidence,
            status: "active".to_string(),
            created_at: Utc::now().to_rfc3339(),
        };
        let refs_json = serde_json::to_string(&card.source_references).unwrap_or_else(|_| "[]".to_string());
        conn.execute(
            "INSERT INTO conversation_assist_cards (id, session_id, kind, title, body, source_references_json, confidence, status, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                card.id,
                card.session_id,
                card.kind,
                card.title,
                card.body,
                refs_json,
                card.confidence,
                card.status,
                card.created_at,
            ],
        )?;
        Ok(card)
    }

    pub fn delete_conversation(&self, session_id: &str) -> Result<(), StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let affected = conn.execute("DELETE FROM conversations WHERE id = ?1", [session_id])?;
        if affected == 0 {
            return Err(StoreError::NotFound(session_id.to_string()));
        }
        Ok(())
    }

    pub fn counts(&self) -> Result<(usize, usize, usize), StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let transcripts: i64 =
            conn.query_row("SELECT COUNT(*) FROM transcripts", [], |r| r.get(0))?;
        let events: i64 = conn.query_row("SELECT COUNT(*) FROM events", [], |r| r.get(0))?;
        let conversations: i64 =
            conn.query_row("SELECT COUNT(*) FROM conversations", [], |r| r.get(0))?;
        Ok((
            transcripts as usize,
            events as usize,
            conversations as usize,
        ))
    }

    fn map_conversation_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<ConversationSessionRecord> {
        let external_int: i64 = row.get(7)?;
        let source_ids_json: String = row.get(8)?;
        let source_ids = serde_json::from_str(&source_ids_json).unwrap_or_default();
        Ok(ConversationSessionRecord {
            id: row.get(0)?,
            title: row.get(1)?,
            started_at: row.get(2)?,
            ended_at: row.get(3)?,
            capture_mode: row.get(4)?,
            asr_provider: row.get(5)?,
            diarization_provider: row.get(6)?,
            external_processing_enabled: external_int != 0,
            source_ids,
        })
    }

    pub fn get_settings_profile(
        &self,
        profile_id: &str,
    ) -> Result<Option<(serde_json::Value, String)>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT settings_json, updated_at FROM voice_settings_profiles WHERE profile_id = ?1",
        )?;
        let row = stmt
            .query_row(params![profile_id], |row| {
                let raw: String = row.get(0)?;
                let updated_at: String = row.get(1)?;
                Ok((raw, updated_at))
            })
            .optional()?;
        Ok(row.map(|(raw, updated_at)| {
            let parsed = serde_json::from_str(&raw).unwrap_or_else(|_| serde_json::json!({}));
            (parsed, updated_at)
        }))
    }

    pub fn upsert_settings_profile(
        &self,
        profile_id: &str,
        patch: &serde_json::Value,
    ) -> Result<(serde_json::Value, String), StoreError> {
        let conn = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let existing: serde_json::Value = conn
            .query_row(
                "SELECT settings_json FROM voice_settings_profiles WHERE profile_id = ?1",
                params![profile_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_else(|| serde_json::json!({}));
        let merged = merge_json_objects(&existing, patch);
        let updated_at = Utc::now().to_rfc3339();
        let serialized = serde_json::to_string(&merged).unwrap_or_else(|_| "{}".to_string());
        conn.execute(
            r#"
            INSERT INTO voice_settings_profiles (profile_id, settings_json, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(profile_id) DO UPDATE SET
                settings_json = excluded.settings_json,
                updated_at = excluded.updated_at
            "#,
            params![profile_id, serialized, updated_at],
        )?;
        Ok((merged, updated_at))
    }

    pub fn delete_settings_profile(&self, profile_id: &str) -> Result<bool, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let affected = conn.execute(
            "DELETE FROM voice_settings_profiles WHERE profile_id = ?1",
            params![profile_id],
        )?;
        Ok(affected > 0)
    }

    pub fn list_settings_profiles(&self) -> Result<Vec<(String, String)>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT profile_id, updated_at FROM voice_settings_profiles ORDER BY profile_id ASC",
        )?;
        let rows = stmt
            .query_map([], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)))?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }
}

pub fn merge_json_objects(
    base: &serde_json::Value,
    patch: &serde_json::Value,
) -> serde_json::Value {
    let mut out = match base {
        serde_json::Value::Object(map) => map.clone(),
        _ => serde_json::Map::new(),
    };
    if let serde_json::Value::Object(patch_map) = patch {
        for (k, v) in patch_map {
            if v.is_null() {
                out.remove(k);
            } else if v.is_object() && out.get(k).is_some_and(|existing| existing.is_object()) {
                let merged_child = merge_json_objects(&out[k], v);
                out.insert(k.clone(), merged_child);
            } else {
                out.insert(k.clone(), v.clone());
            }
        }
    }
    serde_json::Value::Object(out)
}

impl RuntimeStore {
    pub fn save_memory(
        &self,
        category: &str,
        content: &str,
        tags: Vec<String>,
        source: &str,
        importance: i64,
    ) -> Result<MemoryRecord, StoreError> {
        let trimmed = content.trim();
        let normalized = trimmed
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_lowercase();
        let clean_category = if category.trim().is_empty() {
            "fact"
        } else {
            category.trim()
        };
        let clean_source = if source.trim().is_empty() {
            "voice"
        } else {
            source.trim()
        };
        let clamped_importance = importance.clamp(1, 5);
        let now = Utc::now().to_rfc3339();
        let clean_tags: Vec<String> = tags
            .into_iter()
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .collect();
        let tags_json = serde_json::to_string(&clean_tags).unwrap_or_else(|_| "[]".to_string());
        let tags_text = clean_tags.join(" ");

        let conn = self.conn.lock().expect("store mutex poisoned");
        let existing_id: Option<String> = conn
            .query_row(
                "SELECT id FROM memories WHERE normalized_content = ?1",
                params![normalized],
                |row| row.get(0),
            )
            .optional()?;

        let id = if let Some(id) = existing_id {
            conn.execute(
                "UPDATE memories
                 SET updated_at = ?2,
                     category = ?3,
                     content = ?4,
                     tags_json = ?5,
                     importance = MAX(importance, ?6)
                 WHERE id = ?1",
                params![id, now, clean_category, trimmed, tags_json, clamped_importance],
            )?;
            conn.execute(
                "DELETE FROM memories_fts WHERE memory_id = ?1",
                params![id],
            )?;
            conn.execute(
                "INSERT INTO memories_fts (memory_id, content, tags, category) VALUES (?1, ?2, ?3, ?4)",
                params![id, trimmed, tags_text, clean_category],
            )?;
            id
        } else {
            let new_id = Uuid::new_v4().to_string();
            conn.execute(
                "INSERT INTO memories (id, created_at, updated_at, category, content, normalized_content, tags_json, source, importance, recall_count)
                 VALUES (?1, ?2, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0)",
                params![
                    new_id,
                    now,
                    clean_category,
                    trimmed,
                    normalized,
                    tags_json,
                    clean_source,
                    clamped_importance
                ],
            )?;
            conn.execute(
                "INSERT INTO memories_fts (memory_id, content, tags, category) VALUES (?1, ?2, ?3, ?4)",
                params![new_id, trimmed, tags_text, clean_category],
            )?;
            new_id
        };

        conn.query_row(
            "SELECT id, created_at, updated_at, category, content, tags_json, source, importance, recall_count
             FROM memories WHERE id = ?1",
            params![id],
            Self::row_to_memory,
        )
        .map_err(Into::into)
    }

    pub fn list_memories(&self, limit: usize) -> Result<Vec<MemoryRecord>, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let mut stmt = conn.prepare(
            "SELECT id, created_at, updated_at, category, content, tags_json, source, importance, recall_count
             FROM memories
             ORDER BY importance DESC, updated_at DESC
             LIMIT ?1",
        )?;
        let rows = stmt
            .query_map(params![limit.max(1) as i64], Self::row_to_memory)?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn recall_memories(&self, query: &str, limit: usize) -> Result<Vec<MemoryRecord>, StoreError> {
        let max_rows = limit.clamp(1, 20);
        let fts_query = build_fts_query(query);
        let conn = self.conn.lock().expect("store mutex poisoned");

        let mut results: Vec<MemoryRecord> = if let Some(q) = fts_query {
            let mut stmt = conn.prepare(
                "SELECT m.id, m.created_at, m.updated_at, m.category, m.content, m.tags_json, m.source, m.importance, m.recall_count
                 FROM memories_fts f
                 JOIN memories m ON m.id = f.memory_id
                 WHERE memories_fts MATCH ?1
                 ORDER BY (bm25(memories_fts) - (m.importance * 0.25)) ASC, m.updated_at DESC
                 LIMIT ?2",
            )?;
            let mapped = stmt
                .query_map(params![q, max_rows as i64], Self::row_to_memory)?
                .collect::<Result<Vec<_>, _>>()?;
            mapped
        } else {
            let mut stmt = conn.prepare(
                "SELECT id, created_at, updated_at, category, content, tags_json, source, importance, recall_count
                 FROM memories
                 ORDER BY importance DESC, updated_at DESC
                 LIMIT ?1",
            )?;
            let mapped = stmt
                .query_map(params![max_rows as i64], Self::row_to_memory)?
                .collect::<Result<Vec<_>, _>>()?;
            mapped
        };

        // Also surface top core user preferences/pinned memories if room remains and they aren't duplicates.
        if results.len() < max_rows {
            let mut core_stmt = conn.prepare(
                "SELECT id, created_at, updated_at, category, content, tags_json, source, importance, recall_count
                 FROM memories
                 WHERE importance >= 5 OR category = 'preference'
                 ORDER BY importance DESC, updated_at DESC
                 LIMIT ?1",
            )?;
            let core_rows = core_stmt
                .query_map(params![max_rows as i64], Self::row_to_memory)?
                .collect::<Result<Vec<_>, _>>()?;
            for row in core_rows {
                if results.len() >= max_rows {
                    break;
                }
                if !results.iter().any(|r| r.id == row.id) {
                    results.push(row);
                }
            }
        }

        if !results.is_empty() {
            if let Ok(tx) = conn.unchecked_transaction() {
                if let Ok(mut stmt) =
                    tx.prepare_cached("UPDATE memories SET recall_count = recall_count + 1 WHERE id = ?1")
                {
                    for rec in &mut results {
                        let _ = stmt.execute(params![rec.id]);
                        rec.recall_count += 1;
                    }
                }
                let _ = tx.commit();
            }
        }
        Ok(results)
    }

    pub fn delete_memory(&self, id: &str) -> Result<bool, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let affected = conn.execute("DELETE FROM memories WHERE id = ?1", params![id])?;
        conn.execute("DELETE FROM memories_fts WHERE memory_id = ?1", params![id])?;
        Ok(affected > 0)
    }

    pub fn clear_memories(&self) -> Result<usize, StoreError> {
        let conn = self.conn.lock().expect("store mutex poisoned");
        let affected = conn.execute("DELETE FROM memories", [])?;
        conn.execute("DELETE FROM memories_fts", [])?;
        Ok(affected)
    }

    fn row_to_memory(row: &rusqlite::Row<'_>) -> rusqlite::Result<MemoryRecord> {
        let tags_json: String = row.get(5)?;
        let tags = serde_json::from_str::<Vec<String>>(&tags_json).unwrap_or_default();
        Ok(MemoryRecord {
            id: row.get(0)?,
            created_at: row.get(1)?,
            updated_at: row.get(2)?,
            category: row.get(3)?,
            content: row.get(4)?,
            tags,
            source: row.get(6)?,
            importance: row.get(7)?,
            recall_count: row.get(8)?,
        })
    }
}

fn build_fts_query(query: &str) -> Option<String> {
    const STOP_WORDS: &[&str] = &[
        "the", "and", "for", "that", "this", "with", "what", "when", "where", "which",
        "who", "how", "why", "you", "your", "are", "was", "were", "have", "has", "had",
        "did", "does", "can", "could", "would", "should", "about", "from", "into",
        "please", "remember", "recall", "tell", "explain", "ask",
    ];
    let mut terms: Vec<String> = Vec::new();
    for raw in query.split(|c: char| !c.is_alphanumeric() && c != '_' && c != '-') {
        let clean: String = raw
            .chars()
            .filter(|c| c.is_alphanumeric())
            .collect::<String>()
            .to_ascii_lowercase();
        if clean.len() < 2 || STOP_WORDS.contains(&clean.as_str()) {
            continue;
        }
        if !terms.contains(&clean) {
            terms.push(clean);
        }
        if terms.len() >= 10 {
            break;
        }
    }
    if terms.is_empty() {
        None
    } else {
        Some(
            terms
                .into_iter()
                .map(|t| format!("{t}*"))
                .collect::<Vec<_>>()
                .join(" OR "),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stores_transcripts_events_and_conversations() {
        let store = RuntimeStore::in_memory().unwrap();
        let tx = store
            .record_transcript(
                "cleanup",
                "raw text",
                Some("Raw text."),
                Some("parakeet-tdt-coreml-ane"),
                Some("neutral"),
                Some(32_000),
                Some(16_000),
                Some(140),
            )
            .unwrap();
        assert_eq!(store.list_transcripts(10).unwrap().len(), 1);
        assert_eq!(store.list_transcripts(10).unwrap()[0].id, tx.id);

        store
            .record_event("cleanup.completed", "ok", "info", serde_json::json!({"n": 1}))
            .unwrap();
        assert_eq!(store.list_events(10).unwrap().len(), 1);

        let convo = store
            .create_conversation(
                "Design Sync",
                "microphone_and_system_audio",
                "parakeet-tdt-coreml-ane",
                "sortformer-coreml",
                false,
                vec!["mic".to_string()],
            )
            .unwrap();
        let seg = store
            .add_conversation_segment(&convo.id, "me", "Me", 500, Some(1200), "Hey there", "settled", Some(0.95))
            .unwrap();
        store
            .add_assist_card(
                &convo.id,
                "action_item",
                "Follow up",
                "Send updated benchmark numbers",
                vec![seg.id.clone()],
                Some(0.9),
            )
            .unwrap();
        let mut names = HashMap::new();
        names.insert("me".to_string(), "Michael".to_string());
        let mut edits = HashMap::new();
        edits.insert(seg.id.clone(), "Hey team".to_string());
        let updated = store
            .update_conversation(&convo.id, Some("Design Review"), &names, &edits)
            .unwrap();
        assert_eq!(updated.session.title, "Design Review");
        assert_eq!(updated.segments[0].speaker_display_name, "Michael");
        assert_eq!(updated.segments[0].text, "Hey team");
        assert_eq!(updated.assist_cards.len(), 1);
        assert_eq!(updated.assist_cards[0].title, "Follow up");

        let stopped = store.stop_conversation(&convo.id).unwrap();
        assert!(stopped.ended_at.is_some());

        store.delete_conversation(&convo.id).unwrap();
        assert!(matches!(
            store.conversation_detail(&convo.id),
            Err(StoreError::NotFound(_))
        ));
    }

    #[test]
    fn stores_recalls_and_deduplicates_memories_with_fts5() {
        let store = RuntimeStore::in_memory().unwrap();
        let m1 = store
            .save_memory(
                "project",
                "Omniplan staging API runs on port 8840",
                vec!["omniplan".to_string(), "port".to_string()],
                "voice",
                4,
            )
            .unwrap();
        let m1_dup = store
            .save_memory(
                "project",
                "  omniplan   staging api runs on PORT 8840 ",
                vec!["omniplan".to_string()],
                "voice",
                5,
            )
            .unwrap();
        assert_eq!(m1.id, m1_dup.id);
        assert_eq!(m1_dup.importance, 5);

        store
            .save_memory(
                "preference",
                "Always reply concisely in TypeScript examples",
                vec!["style".to_string()],
                "ui",
                5,
            )
            .unwrap();

        let recalled = store.recall_memories("what port does omniplan run on?", 5).unwrap();
        assert!(!recalled.is_empty());
        assert_eq!(recalled[0].id, m1.id);
        assert_eq!(recalled[0].recall_count, 1);

        assert!(store.delete_memory(&m1.id).unwrap());
        assert_eq!(store.list_memories(10).unwrap().len(), 1);
    }
}
