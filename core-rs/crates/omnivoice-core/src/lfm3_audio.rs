use std::borrow::Cow;
use std::collections::{HashMap, VecDeque};
use std::f64::consts::PI;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::{Duration, Instant};

use half::f16;
use image::imageops::FilterType;
use ort::session::builder::GraphOptimizationLevel;
use ort::session::{Session, SessionInputValue, SessionOutputs};
use ort::value::{DynValue, Tensor, TensorElementType, ValueType};
use realfft::num_complex::Complex;
use realfft::{ComplexToReal, RealFftPlanner, RealToComplex};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;
use tokenizers::pipeline::{EncodeOptions, Tokenizer};

use crate::models::ModelManager;
use crate::omni_router::{
    assess_query_complexity, builtin_escalation_tool_json, builtin_remember_memory_tool_json,
    parse_lfm3_tool_calls, ComplexityAssessment, RouteTarget,
};
use crate::titans_lmm::{
    GlobalKvLayerSlice, GlobalKvMemoryBank, LFM3_GLOBAL_ATTN_LAYERS, TITANS_LFM3_SWA_LAYERS,
};

// Default special token IDs from LiquidAI/LFM3-Audio-2B-ONNX & LFM3-Omni-2B-ONNX tokenizer.json
const TOK_PAD: i64 = 124_893;
const TOK_IM_END: i64 = 124_900;
const TOK_AUDIO_START: i64 = 125_012;
const TOK_TEXT_END: i64 = 125_014;
const TOK_MIXED_START: i64 = 125_015;
const TOK_IMAGE: i64 = 125_030;
const TOK_AUDIO: i64 = 125_031;
const TOK_AUDIO_OUT: i64 = 125_032;

const VISION_PATCH_SIZE: usize = 16;
const VISION_MERGE_SIZE: usize = 2;
const VISION_TEMPORAL_PATCH: usize = 2;
const VISION_MIN_PIXELS: usize = 65_536;
const VISION_MAX_PIXELS: usize = 1_048_576;

const NUM_CODEBOOKS: usize = 12;
const CODEBOOK_SIZE: usize = 2017;
const AUDIO_EOS_CODE: i64 = 2016;
const MASKGIT_SCHEDULE: [usize; 3] = [4, 4, 4];
const INTERLEAVED_N_TEXT: usize = 6;
const INTERLEAVED_N_AUDIO: usize = 12;

const MEL_SAMPLE_RATE: u32 = 16_000;
const MEL_BINS: usize = 128;
const MEL_N_FFT: usize = 400;
const MEL_WIN_LEN: usize = 400;
const MEL_HOP_LEN: usize = 160;
const MEL_LOG_FLOOR: f64 = -12.0;
const MEL_OFFSET: f64 = 4.0;
const MEL_DIVISOR: f64 = 4.0;
const ENCODER_HIDDEN: usize = 768;

const CODEC_SAMPLE_RATE: u32 = 24_000;
const CODEC_N_FFT: usize = 1280;
const CODEC_HOP_LEN: usize = 320;

const DEFAULT_IDLE_UNLOAD_SECONDS: u64 = 900;
const PREFIX_CACHE_CAPACITY: usize = 8;
const MAX_KV_MEMORY_TOKENS: usize = 1536;
const TRIE_ROOT_BOOST: f32 = 1.1;
const TRIE_CONTINUATION_BOOST: f32 = 2.6;

#[derive(Debug, Error)]
pub enum Lfm3AudioError {
    #[error("LFM3-Audio-2B model is not installed ({0})")]
    NotInstalled(String),
    #[error("invalid audio input: {0}")]
    InvalidAudio(String),
    #[error("tokenizer error: {0}")]
    Tokenizer(String),
    #[error("ONNX runtime error: {0}")]
    Onnx(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct KvMemoryStatus {
    pub tokens: usize,
    pub bytes: usize,
    pub layers: usize,
    pub entries: usize,
    pub persisted_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OmniRuntimeStatus {
    pub provider_id: String,
    pub installed: bool,
    pub loaded: bool,
    pub vision_capable: bool,
    pub vision_loaded: bool,
    pub precision: String,
    pub model_dir: String,
    pub missing_files: Vec<String>,
    pub load_time_ms: Option<u64>,
    pub last_used_seconds_ago: Option<u64>,
    #[serde(default)]
    pub kv_memory_tokens: usize,
    #[serde(default)]
    pub kv_memory_bytes: usize,
    #[serde(default)]
    pub kv_memory_entries: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OmniDictateRequest {
    #[serde(default = "default_style")]
    pub style: String,
    #[serde(default)]
    pub language: Option<String>,
    #[serde(default)]
    pub vocabulary: Vec<String>,
    #[serde(default)]
    pub app_context: String,
    #[serde(default)]
    pub max_tokens: Option<usize>,
}

fn default_style() -> String {
    "neutral".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OmniDictateResponse {
    pub text: String,
    pub provider: String,
    pub mode: String,
    pub llm_applied: bool,
    pub latency_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OmniTranslateOutcome {
    pub text: String,
    pub source_language: String,
    pub target_language: String,
    pub wav_bytes: Option<Vec<u8>>,
    pub latency_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OmniRouteResponse {
    pub decision: String,
    pub text: String,
    pub transcript: Option<String>,
    pub refined_query: Option<String>,
    pub reason: String,
    pub tool_name: Option<String>,
    pub tool_arguments: Option<serde_json::Map<String, Value>>,
    pub complexity_score: f32,
    pub wav_base64: Option<String>,
    pub latency_ms: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum GenMode {
    Text,
    Audio,
    Interleaved,
}

#[derive(Debug, Clone)]
enum DecoderInputSlot {
    InputIds,
    AttentionMask,
    PositionIds,
    LogitsToKeep,
    AudioFeatures,
    AudioOutCodes,
    ImageFeatures,
    VideoFeatures,
    Cache(usize),
}

struct DecoderMetadata {
    input_plan: Vec<(String, DecoderInputSlot)>,
    cache_slot_count: usize,
    cache_slot_names: Vec<String>,
    cache_slot_is_f16: Vec<bool>,
    global_kv_slots: Vec<(usize, usize, usize)>, // (layer_idx, key_slot_idx, value_slot_idx)
    swa_kv_slots: Vec<(usize, usize, usize)>,    // (layer_idx, key_slot_idx, value_slot_idx)
    hidden_dim: usize,
    present_to_cache_slot: Vec<(String, usize)>,
    keep_one_tensor: Tensor<i64>,
    empty_audio_features: Tensor<f32>,
    empty_image_features: Tensor<f32>,
    empty_video_features: Tensor<f32>,
    empty_audio_out_codes: Tensor<i64>,
}

/// Owned snapshot of an ONNX KV/convolution cache tensor for cross-turn prefix reuse.
#[derive(Clone)]
enum CachedTensor {
    Float32 { shape: Vec<usize>, data: Vec<f32> },
    Float16 { shape: Vec<usize>, data: Vec<f16> },
    Int64 { shape: Vec<usize>, data: Vec<i64> },
}

impl CachedTensor {
    fn from_dyn_value(val: &DynValue) -> Result<Self, Lfm3AudioError> {
        match val.dtype() {
            ValueType::Tensor {
                ty: TensorElementType::Float32,
                ..
            } => {
                let (shape, data) = val
                    .try_extract_tensor::<f32>()
                    .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
                let dims = shape.iter().map(|&d| d.max(0) as usize).collect();
                Ok(Self::Float32 {
                    shape: dims,
                    data: data.to_vec(),
                })
            }
            ValueType::Tensor {
                ty: TensorElementType::Float16,
                ..
            } => {
                let (shape, data) = val
                    .try_extract_tensor::<f16>()
                    .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
                let dims = shape.iter().map(|&d| d.max(0) as usize).collect();
                Ok(Self::Float16 {
                    shape: dims,
                    data: data.to_vec(),
                })
            }
            ValueType::Tensor {
                ty: TensorElementType::Int64,
                ..
            } => {
                let (shape, data) = val
                    .try_extract_tensor::<i64>()
                    .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
                let dims = shape.iter().map(|&d| d.max(0) as usize).collect();
                Ok(Self::Int64 {
                    shape: dims,
                    data: data.to_vec(),
                })
            }
            other => Err(Lfm3AudioError::Onnx(format!(
                "unsupported prefix-cache dtype: {other:?}"
            ))),
        }
    }

    fn to_dyn_value(&self) -> Result<DynValue, Lfm3AudioError> {
        match self {
            Self::Float32 { shape, data } => Tensor::from_array((shape.clone(), data.clone()))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))
                .map(|t| t.into_dyn()),
            Self::Float16 { shape, data } => Tensor::from_array((shape.clone(), data.clone()))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))
                .map(|t| t.into_dyn()),
            Self::Int64 { shape, data } => Tensor::from_array((shape.clone(), data.clone()))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))
                .map(|t| t.into_dyn()),
        }
    }
}

struct PrefixCacheEntry {
    kv_gen: u64,
    prefix_ids: Vec<i64>,
    tensors: Vec<Option<CachedTensor>>,
    last_used_seq: u64,
}

#[derive(Default)]
struct PrefixStateCache {
    entries: Vec<PrefixCacheEntry>,
    clock: u64,
    hits: u64,
    misses: u64,
}

impl PrefixStateCache {
    fn restore(
        &mut self,
        kv_gen: u64,
        prefix_ids: &[i64],
    ) -> Result<Option<Vec<Option<DynValue>>>, Lfm3AudioError> {
        if let Some(entry) = self
            .entries
            .iter_mut()
            .find(|e| e.kv_gen == kv_gen && e.prefix_ids == prefix_ids)
        {
            self.clock += 1;
            self.hits += 1;
            entry.last_used_seq = self.clock;
            let mut restored = Vec::with_capacity(entry.tensors.len());
            for slot in &entry.tensors {
                match slot {
                    Some(ct) => restored.push(Some(ct.to_dyn_value()?)),
                    None => restored.push(None),
                }
            }
            return Ok(Some(restored));
        }
        self.misses += 1;
        Ok(None)
    }

    fn insert(
        &mut self,
        kv_gen: u64,
        prefix_ids: Vec<i64>,
        caches: &[Option<DynValue>],
    ) -> Result<(), Lfm3AudioError> {
        let mut tensors = Vec::with_capacity(caches.len());
        for slot in caches {
            match slot {
                Some(v) => tensors.push(Some(CachedTensor::from_dyn_value(v)?)),
                None => tensors.push(None),
            }
        }
        self.clock += 1;
        let seq = self.clock;
        if let Some(existing) = self
            .entries
            .iter_mut()
            .find(|e| e.kv_gen == kv_gen && e.prefix_ids == prefix_ids)
        {
            existing.tensors = tensors;
            existing.last_used_seq = seq;
            return Ok(());
        }
        if self.entries.len() >= PREFIX_CACHE_CAPACITY {
            if let Some((evict_idx, _)) = self
                .entries
                .iter()
                .enumerate()
                .min_by_key(|(_, e)| e.last_used_seq)
            {
                self.entries.swap_remove(evict_idx);
            }
        }
        self.entries.push(PrefixCacheEntry {
            kv_gen,
            prefix_ids,
            tensors,
            last_used_seq: seq,
        });
        Ok(())
    }
}

/// Deterministic subword prefix-trie for zero-overhead decode-time vocabulary biasing.
/// Keeps custom terms (code identifiers, brands, UI labels) out of the static system prompt
/// so the tri-hybrid prefix KV/conv cache stays warm while boosting exact spellings inside argmax.
#[derive(Default)]
struct TrieNode {
    children: Vec<(i64, usize)>,
}

struct VocabTrieBiaser {
    nodes: Vec<TrieNode>,
    active_states: Vec<(usize, usize)>, // (node_idx, depth)
    scratch_bonuses: Vec<(usize, f32)>,
}

impl VocabTrieBiaser {
    fn from_terms(tokenizer: &Tokenizer, terms: &[String]) -> Option<Self> {
        if terms.is_empty() {
            return None;
        }
        let mut nodes = vec![TrieNode::default()];
        let encode_opts = EncodeOptions::no_specials();
        let mut inserted_any = false;

        for raw in terms.iter().take(64) {
            let trimmed = raw.trim();
            if trimmed.len() < 3 {
                continue;
            }
            // Insert both bare and leading-space forms so BPE tokenizers match mid-sentence tokens.
            let forms = [trimmed.to_string(), format!(" {trimmed}")];
            for form in &forms {
                if let Ok(encodings) = tokenizer.encode(form.as_str(), &encode_opts).wait() {
                    if let Some(first) = encodings.first() {
                        let ids: Vec<i64> = first.ids().iter().map(|t| t.id() as i64).collect();
                        if ids.is_empty() || ids.len() > 16 {
                            continue;
                        }
                        let mut cur = 0usize;
                        for &tid in &ids {
                            if let Some(&(_, next_idx)) =
                                nodes[cur].children.iter().find(|&&(k, _)| k == tid)
                            {
                                cur = next_idx;
                            } else {
                                let next_idx = nodes.len();
                                nodes.push(TrieNode::default());
                                nodes[cur].children.push((tid, next_idx));
                                cur = next_idx;
                            }
                        }
                        inserted_any = true;
                    }
                }
            }
        }

        if !inserted_any {
            return None;
        }

        Some(Self {
            nodes,
            active_states: vec![(0, 0)],
            scratch_bonuses: Vec::with_capacity(64),
        })
    }

    fn next_bonuses(&mut self) -> &[(usize, f32)] {
        self.scratch_bonuses.clear();
        for &(node_idx, depth) in &self.active_states {
            let boost = if depth == 0 {
                TRIE_ROOT_BOOST
            } else {
                TRIE_CONTINUATION_BOOST
            };
            for &(tid, _) in &self.nodes[node_idx].children {
                if let Ok(idx) = usize::try_from(tid) {
                    if let Some(existing) =
                        self.scratch_bonuses.iter_mut().find(|(k, _)| *k == idx)
                    {
                        if boost > existing.1 {
                            existing.1 = boost;
                        }
                    } else {
                        self.scratch_bonuses.push((idx, boost));
                    }
                }
            }
        }
        &self.scratch_bonuses
    }

    fn advance(&mut self, emitted_token: i64) {
        let mut next_states: Vec<(usize, usize)> = Vec::with_capacity(self.active_states.len() + 1);
        next_states.push((0, 0));
        for &(node_idx, depth) in &self.active_states {
            if let Some(&(_, child_idx)) = self.nodes[node_idx]
                .children
                .iter()
                .find(|&&(k, _)| k == emitted_token)
            {
                if !self.nodes[child_idx].children.is_empty()
                    && !next_states.iter().any(|&(n, _)| n == child_idx)
                {
                    next_states.push((child_idx, depth + 1));
                }
            }
        }
        self.active_states = next_states;
    }
}

struct SparseMelFilter {
    start_bin: usize,
    weights: Vec<f64>,
}

struct LoadedModel {
    provider_id: String,
    model_dir: PathBuf,
    is_omni: bool,
    audio_feat_dim: usize,
    audio_encoder: Option<Session>,  // lazy-loaded only when audio input is provided
    vision_encoder: Option<Session>, // lazy-loaded only when image input is provided
    decoder: Session,
    decoder_meta: DecoderMetadata,
    prefix_cache: PrefixStateCache,
    depth_decoder: Option<Session>,  // lazy-loaded only when TTS/audio generation runs
    codec_decoder: Option<Session>,  // lazy-loaded only when 24 kHz WAV synthesis runs
    tokenizer: Tokenizer,
    sparse_mel_filters: Vec<SparseMelFilter>,
    last_used: Instant,
    load_time_ms: u64,
}

#[derive(Default, Clone)]
struct LoadedStatusSnapshot {
    loaded: bool,
    provider_id: Option<String>,
    vision_loaded: bool,
    load_time_ms: Option<u64>,
    last_used: Option<Instant>,
}

pub struct Lfm3AudioRuntime {
    inner: Mutex<Option<LoadedModel>>,
    status_cache: RwLock<LoadedStatusSnapshot>,
    kv_memory_path: Option<PathBuf>,
    kv_memory: RwLock<Option<GlobalKvMemoryBank>>,
    kv_memory_generation: AtomicU64,
    kv_memory_entries: AtomicUsize,
    idle_unload_after: Duration,
}

impl Default for Lfm3AudioRuntime {
    fn default() -> Self {
        Self::new()
    }
}

impl Lfm3AudioRuntime {
    pub fn new() -> Self {
        Self {
            inner: Mutex::new(None),
            status_cache: RwLock::new(LoadedStatusSnapshot::default()),
            kv_memory_path: None,
            kv_memory: RwLock::new(None),
            kv_memory_generation: AtomicU64::new(0),
            kv_memory_entries: AtomicUsize::new(0),
            idle_unload_after: Duration::from_secs(DEFAULT_IDLE_UNLOAD_SECONDS),
        }
    }

    /// Creates a runtime backed by a persistent on-disk `GlobalKvMemoryBank` (`ember_kv_memory.bin`).
    /// If the file already exists, loads its 6 global-attention KV layers immediately.
    pub fn with_kv_memory_path(path: PathBuf) -> Self {
        let loaded_bank = if path.is_file() {
            GlobalKvMemoryBank::load_from_path(&path).ok()
        } else {
            None
        };
        let initial_gen = if loaded_bank.is_some() { 1 } else { 0 };
        let initial_entries = if loaded_bank.is_some() { 1 } else { 0 };
        Self {
            inner: Mutex::new(None),
            status_cache: RwLock::new(LoadedStatusSnapshot::default()),
            kv_memory_path: Some(path),
            kv_memory: RwLock::new(loaded_bank),
            kv_memory_generation: AtomicU64::new(initial_gen),
            kv_memory_entries: AtomicUsize::new(initial_entries),
            idle_unload_after: Duration::from_secs(DEFAULT_IDLE_UNLOAD_SECONDS),
        }
    }

    pub fn kv_memory_status(&self) -> KvMemoryStatus {
        let guard = self.kv_memory.read().ok();
        let bank = guard.as_deref().and_then(|o| o.as_ref());
        KvMemoryStatus {
            tokens: bank.map_or(0, |b| b.past_seq_len),
            bytes: bank.map_or(0, GlobalKvMemoryBank::total_bytes),
            layers: bank.map_or(0, |b| b.layers.len()),
            entries: self.kv_memory_entries.load(Ordering::Relaxed),
            persisted_path: self
                .kv_memory_path
                .as_ref()
                .map(|p| p.to_string_lossy().into_owned()),
        }
    }

    /// Appends a fact or session note directly into LFM3's 6 global-attention KV layers
    /// (`[2, 6, 10, 14, 18, 22]`) and persists `ember_kv_memory.bin` to disk.
    pub fn remember_kv_memory(
        &self,
        models: &ModelManager,
        text: &str,
    ) -> Result<KvMemoryStatus, Lfm3AudioError> {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Err(Lfm3AudioError::InvalidArgument(
                "memory text must not be empty".to_string(),
            ));
        }
        let existing_bank = self.kv_memory.read().ok().and_then(|g| g.clone());
        let formatted = if existing_bank.is_some() {
            format!("\n- {trimmed}")
        } else {
            format!("<|startoftext|>Saved memory notes:\n- {trimmed}")
        };

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();

        let encode_opts = EncodeOptions::no_specials();
        let enc = loaded
            .tokenizer
            .encode(formatted.as_str(), &encode_opts)
            .wait()
            .map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))?;
        let new_ids: Vec<i64> = enc
            .first()
            .map(|e| e.ids().iter().map(|t| t.id() as i64).collect())
            .unwrap_or_default();
        if new_ids.is_empty() {
            return Ok(self.kv_memory_status());
        }

        let (mut caches, past_len) = match existing_bank.as_ref() {
            Some(bank) if bank.past_seq_len > 0 => (
                seed_global_kv_caches(&loaded.decoder, &loaded.decoder_meta, bank)?,
                bank.past_seq_len,
            ),
            _ => (init_decoder_caches(&loaded.decoder, &loaded.decoder_meta)?, 0),
        };

        let audio_feat_dim = loaded.audio_feat_dim;
        let _ = run_decoder_step(
            &mut loaded.decoder,
            &loaded.decoder_meta,
            &mut caches,
            &new_ids,
            past_len,
            &[],
            0,
            audio_feat_dim,
            &[],
            0,
            &[],
            false,
            None,
        )?;
        let total_len = past_len + new_ids.len();
        let new_bank = extract_global_kv_bank(&caches, &loaded.decoder_meta, total_len)?;

        if let Some(path) = self.kv_memory_path.as_ref() {
            save_kv_bank_atomic(&new_bank, path)?;
        }
        if let Ok(mut slot) = self.kv_memory.write() {
            *slot = Some(new_bank);
        }
        self.kv_memory_generation.fetch_add(1, Ordering::Relaxed);
        self.kv_memory_entries.fetch_add(1, Ordering::Relaxed);
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);
        Ok(self.kv_memory_status())
    }

    /// Rebuilds the 6-layer Global-KV memory bank cleanly from a list of saved facts.
    pub fn rebuild_kv_memory(
        &self,
        models: &ModelManager,
        facts: &[String],
    ) -> Result<KvMemoryStatus, Lfm3AudioError> {
        let cleaned: Vec<&str> = facts
            .iter()
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .collect();
        if cleaned.is_empty() {
            return self.clear_kv_memory();
        }
        let mut block = String::from("<|startoftext|>Saved memory notes:");
        for f in &cleaned {
            block.push_str("\n- ");
            block.push_str(f);
        }

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();

        let encode_opts = EncodeOptions::no_specials();
        let enc = loaded
            .tokenizer
            .encode(block.as_str(), &encode_opts)
            .wait()
            .map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))?;
        let ids: Vec<i64> = enc
            .first()
            .map(|e| e.ids().iter().map(|t| t.id() as i64).collect())
            .unwrap_or_default();
        if ids.is_empty() {
            return self.clear_kv_memory();
        }

        let mut caches = init_decoder_caches(&loaded.decoder, &loaded.decoder_meta)?;
        let audio_feat_dim = loaded.audio_feat_dim;
        let _ = run_decoder_step(
            &mut loaded.decoder,
            &loaded.decoder_meta,
            &mut caches,
            &ids,
            0,
            &[],
            0,
            audio_feat_dim,
            &[],
            0,
            &[],
            false,
            None,
        )?;
        let new_bank = extract_global_kv_bank(&caches, &loaded.decoder_meta, ids.len())?;

        if let Some(path) = self.kv_memory_path.as_ref() {
            save_kv_bank_atomic(&new_bank, path)?;
        }
        if let Ok(mut slot) = self.kv_memory.write() {
            *slot = Some(new_bank);
        }
        self.kv_memory_generation.fetch_add(1, Ordering::Relaxed);
        self.kv_memory_entries
            .store(cleaned.len(), Ordering::Relaxed);
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);
        Ok(self.kv_memory_status())
    }

    /// Clears the in-transformer Global-KV memory bank and removes its persisted disk file.
    pub fn clear_kv_memory(&self) -> Result<KvMemoryStatus, Lfm3AudioError> {
        if let Ok(mut slot) = self.kv_memory.write() {
            *slot = None;
        }
        if let Some(path) = self.kv_memory_path.as_ref() {
            if path.is_file() {
                let _ = std::fs::remove_file(path);
            }
        }
        self.kv_memory_generation.fetch_add(1, Ordering::Relaxed);
        self.kv_memory_entries.store(0, Ordering::Relaxed);
        Ok(self.kv_memory_status())
    }

    fn sync_status_cache(&self, slot: &Option<LoadedModel>) {
        if let Ok(mut snap) = self.status_cache.write() {
            match slot.as_ref() {
                Some(m) => {
                    snap.loaded = true;
                    snap.provider_id = Some(m.provider_id.clone());
                    snap.vision_loaded = m.vision_encoder.is_some();
                    snap.load_time_ms = Some(m.load_time_ms);
                    snap.last_used = Some(m.last_used);
                }
                None => {
                    *snap = LoadedStatusSnapshot::default();
                }
            }
        }
    }

    pub fn status(&self, models: &ModelManager) -> OmniRuntimeStatus {
        let (provider_id, dir, installed) = models.preferred_lfm3_bundle();
        let missing = if installed {
            Vec::new()
        } else {
            models.missing_lfm3_files(provider_id)
        };
        // Read lock-free status snapshot so polling `/api/omni/status` NEVER blocks behind
        // multi-second ONNX inference holding `self.inner`.
        let snap = self
            .status_cache
            .read()
            .map(|g| g.clone())
            .unwrap_or_default();
        let active_provider = snap
            .provider_id
            .unwrap_or_else(|| provider_id.to_string());
        let vision_capable = active_provider == "lfm3-omni-2b";
        let kv_status = self.kv_memory_status();
        OmniRuntimeStatus {
            provider_id: active_provider,
            installed,
            loaded: snap.loaded,
            vision_capable,
            vision_loaded: snap.vision_loaded,
            precision: if vision_capable {
                "q4+q8v".to_string()
            } else {
                "q4".to_string()
            },
            model_dir: dir.to_string_lossy().into_owned(),
            missing_files: missing,
            load_time_ms: snap.load_time_ms,
            last_used_seconds_ago: snap.last_used.map(|t| t.elapsed().as_secs()),
            kv_memory_tokens: kv_status.tokens,
            kv_memory_bytes: kv_status.bytes,
            kv_memory_entries: kv_status.entries,
        }
    }

    pub fn unload(&self) -> bool {
        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let was_loaded = guard.is_some();
        *guard = None;
        self.sync_status_cache(&guard);
        was_loaded
    }

    pub fn maybe_unload_if_idle(&self) -> bool {
        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        if let Some(m) = guard.as_ref() {
            if m.last_used.elapsed() >= self.idle_unload_after {
                *guard = None;
                self.sync_status_cache(&guard);
                return true;
            }
        }
        false
    }

    /// Transcribe or clean dictation directly from WAV/PCM16 audio in a single pass.
    pub fn dictate(
        &self,
        models: &ModelManager,
        wav_bytes: &[u8],
        req: &OmniDictateRequest,
    ) -> Result<OmniDictateResponse, Lfm3AudioError> {
        let started = Instant::now();
        let samples = parse_wav_to_16k_mono(wav_bytes)?;
        let style_lower = req.style.trim().to_ascii_lowercase();
        let is_raw = style_lower == "raw";

        // Keep the system prompt strictly static so the tri-hybrid KV/conv prefix cache hits on
        // every consecutive dictation turn; pass dynamic app context/vocab in the short user suffix
        // AND bias exact spellings deterministically inside greedy argmax via `VocabTrieBiaser`.
        let system_prompt = build_dictation_static_system_prompt(&style_lower, req.language.as_deref());

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();
        let active_provider = loaded.provider_id.clone();
        let audio_tag = if loaded.is_omni {
            "<|vision_start|><|audio|><|vision_end|>"
        } else {
            "<|audio|>"
        };

        let user_content = if is_raw {
            audio_tag.to_string()
        } else {
            build_dictation_user_turn(audio_tag, &req.vocabulary, &req.app_context)
        };
        let prefill = if is_raw { None } else { Some("<think></think>") };
        let (prefix_prompt, suffix_prompt) =
            format_chat_prompt_parts(&system_prompt, Some(&user_content), &[], prefill);

        let max_tokens = req.max_tokens.unwrap_or(512).clamp(32, 1024);
        let gen = run_generation_on_loaded(
            loaded,
            &prefix_prompt,
            &suffix_prompt,
            Some(&samples),
            None,
            max_tokens,
            None,
            true,
            true,
            &req.vocabulary,
            None,
            0,
        )?;
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);
        let text = sanitize_model_text(&gen.text);
        let text = if is_raw {
            text
        } else {
            crate::self_correction::resolve_self_corrections(&text)
        };

        Ok(OmniDictateResponse {
            text,
            provider: active_provider,
            mode: if is_raw {
                "asr".to_string()
            } else {
                "omni_dictate".to_string()
            },
            llm_applied: !is_raw,
            latency_ms: started.elapsed().as_millis() as u64,
        })
    }

    /// Translate speech directly from audio into target_language text (and optionally speak it).
    pub fn translate_audio(
        &self,
        models: &ModelManager,
        wav_bytes: &[u8],
        source_language: &str,
        target_language: &str,
        speak: bool,
        voice: &str,
    ) -> Result<OmniTranslateOutcome, Lfm3AudioError> {
        let started = Instant::now();
        let samples = parse_wav_to_16k_mono(wav_bytes)?;
        let target_name = normalize_language_name(target_language);
        let source_name = if source_language.trim().is_empty()
            || source_language.eq_ignore_ascii_case("auto")
            || source_language.eq_ignore_ascii_case("multi")
        {
            "spoken audio".to_string()
        } else {
            normalize_language_name(source_language)
        };

        let system_prompt = if source_name == "spoken audio" {
            format!(
                "Translate the following speech into {target_name} in text form. Output ONLY the natural {target_name} translation with accurate punctuation and no commentary."
            )
        } else {
            format!(
                "Translate the following speech from {source_name} to {target_name} in text form. Output ONLY the natural {target_name} translation."
            )
        };

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();
        let audio_tag = if loaded.is_omni {
            "<|vision_start|><|audio|><|vision_end|>"
        } else {
            "<|audio|>"
        };

        let (prefix_prompt, suffix_prompt) = format_chat_prompt_parts(
            &system_prompt,
            Some(audio_tag),
            &[],
            Some("<think></think>"),
        );
        let gen = run_generation_on_loaded(
            loaded,
            &prefix_prompt,
            &suffix_prompt,
            Some(&samples),
            None,
            512,
            None,
            true,
            true,
            &[],
            None,
            0,
        )?;
        let translated_text = sanitize_model_text(&gen.text);

        let wav_out = if speak && !translated_text.is_empty() {
            let tts_sys = format!(
                "Perform TTS in {target_name} using a {} voice.",
                normalize_voice(voice)
            );
            let (tts_prefix, tts_suffix) = format_chat_prompt_parts(
                &tts_sys,
                Some(&translated_text),
                &[],
                Some("<|audio_start|>"),
            );
            let tts_gen = run_generation_on_loaded(
                loaded,
                &tts_prefix,
                &tts_suffix,
                None,
                None,
                512,
                Some(GenMode::Audio),
                false,
                false,
                &[],
                None,
                0,
            )?;
            if !tts_gen.audio_frames.is_empty() {
                let wave = decode_codec_frames(loaded, &tts_gen.audio_frames)?;
                Some(encode_pcm_to_wav_24k(&wave))
            } else {
                None
            }
        } else {
            None
        };
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);

        Ok(OmniTranslateOutcome {
            text: translated_text,
            source_language: source_name,
            target_language: target_name,
            wav_bytes: wav_out,
            latency_ms: started.elapsed().as_millis() as u64,
        })
    }

    /// Synthesize 24 kHz WAV speech using LiquidCodec.
    pub fn synthesize_speech(
        &self,
        models: &ModelManager,
        text: &str,
        language: &str,
        voice: &str,
    ) -> Result<Vec<u8>, Lfm3AudioError> {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Err(Lfm3AudioError::InvalidArgument(
                "text must not be empty".to_string(),
            ));
        }
        let lang_name = normalize_tts_language_name(language);
        let sys = format!(
            "Perform TTS in {lang_name} using a {} voice.",
            normalize_voice(voice)
        );
        let (prefix_prompt, suffix_prompt) =
            format_chat_prompt_parts(&sys, Some(trimmed), &[], Some("<|audio_start|>"));

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();

        let gen = run_generation_on_loaded(
            loaded,
            &prefix_prompt,
            &suffix_prompt,
            None,
            None,
            512,
            Some(GenMode::Audio),
            false,
            false,
            &[],
            None,
            0,
        )?;
        if gen.audio_frames.is_empty() {
            loaded.last_used = Instant::now();
            self.sync_status_cache(&guard);
            return Err(Lfm3AudioError::Onnx(
                "LFM3-Audio did not emit any speech frames".to_string(),
            ));
        }
        let wave = decode_codec_frames(loaded, &gen.audio_frames)?;
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);
        Ok(encode_pcm_to_wav_24k(&wave))
    }

    /// Smart router + local omni responder:
    /// - If text-only and clearly complex/explicitly agent-targeted, escalates immediately (<1ms).
    /// - If audio, performs 1-pass comprehension + tool/escalation decision; answers simple questions
    ///   locally (with optional 24 kHz speech) and escalates complex/coding/workspace turns with a
    ///   clean refined transcript for Frontier LLMs.
    pub fn route_and_answer(
        &self,
        models: &ModelManager,
        wav_bytes: Option<&[u8]>,
        image_bytes: Option<&[u8]>,
        text_prompt: Option<&str>,
        memory_context: Option<&str>,
        vocabulary: &[String],
        extra_tools: &[Value],
        speak: bool,
        voice: &str,
        has_active_context: bool,
    ) -> Result<OmniRouteResponse, Lfm3AudioError> {
        let started = Instant::now();
        let has_image = image_bytes.is_some_and(|b| !b.is_empty());

        // Fast deterministic pre-check when text is already present.
        if let Some(txt) = text_prompt.map(str::trim).filter(|s| !s.is_empty()) {
            let pre: ComplexityAssessment = assess_query_complexity(txt, has_active_context);
            if pre.target == RouteTarget::EscalateComplex && wav_bytes.is_none() {
                return Ok(OmniRouteResponse {
                    decision: "escalate".to_string(),
                    text: String::new(),
                    transcript: Some(txt.to_string()),
                    refined_query: Some(txt.to_string()),
                    reason: pre.reasons.join("; "),
                    tool_name: pre.explicit_agent,
                    tool_arguments: None,
                    complexity_score: pre.score,
                    wav_base64: None,
                    latency_ms: started.elapsed().as_millis() as u64,
                });
            }
        }

        let samples = match wav_bytes {
            Some(bytes) if !bytes.is_empty() => Some(parse_wav_to_16k_mono(bytes)?),
            _ => None,
        };
        if samples.is_none() && !has_image && text_prompt.map(str::trim).unwrap_or("").is_empty() {
            return Err(Lfm3AudioError::InvalidArgument(
                "audio, image, or text prompt is required".to_string(),
            ));
        }

        let mut all_tools = vec![
            builtin_escalation_tool_json(),
            builtin_remember_memory_tool_json(),
        ];
        all_tools.extend(extra_tools.iter().cloned());

        // Keep the system+tools block 100% static so the ~300-token router prefix is prefilled
        // ONCE and restored from `prefix_cache` on every subsequent turn. Dynamic memory/vocab
        // context travels in the short user suffix + deterministic `VocabTrieBiaser`.
        let sys = "You are OmniCadence's fast on-device voice/vision assistant and smart router.\n\
             - Answer simple factual questions, quick definitions, image/screen readings, short translations, greetings, or everyday conversational turns concisely.\n\
             - If the user asks you to remember a preference, fact, or project detail, call `remember_memory`.\n\
             - If the user asks for coding, debugging, complex multi-step reasoning, architecture comparison, live web search, current events, multi-step UI automation, or mentions Claude/Codex/Gemini/Kimi/GLM/Ember, call `escalate_to_heavy_llm` instead of guessing.";

        let mut guard = self.inner.lock().expect("lfm3 mutex poisoned");
        let loaded = Self::ensure_loaded(&mut guard, models)?;
        loaded.last_used = Instant::now();
        let active_provider = loaded.provider_id.clone();

        if has_image && !loaded.is_omni {
            return Ok(OmniRouteResponse {
                decision: "escalate".to_string(),
                text: String::new(),
                transcript: text_prompt.map(|s| s.trim().to_string()),
                refined_query: text_prompt.map(|s| s.trim().to_string()),
                reason: "Image/screenshot understanding requires LFM3-Omni-2B or Frontier vision model".to_string(),
                tool_name: None,
                tool_arguments: None,
                complexity_score: 0.75,
                wav_base64: None,
                latency_ms: started.elapsed().as_millis() as u64,
            });
        }

        let audio_tag = if loaded.is_omni {
            "<|vision_start|><|audio|><|vision_end|>"
        } else {
            "<|audio|>"
        };
        let image_tag = "<|vision_start|><|image|><|vision_end|>";
        let user_text = text_prompt.map(str::trim).filter(|s| !s.is_empty());

        let mut user_parts: Vec<String> = Vec::new();
        if let Some(mem) = memory_context.map(str::trim).filter(|s| !s.is_empty()) {
            user_parts.push(format!("[Saved memories]\n{mem}"));
        }
        if !vocabulary.is_empty() {
            let vocab_list: Vec<&str> = vocabulary.iter().take(32).map(|s| s.as_str()).collect();
            user_parts.push(format!("[Vocabulary: {}]", vocab_list.join(", ")));
        }
        if has_image {
            user_parts.push(image_tag.to_string());
        }
        if samples.is_some() {
            user_parts.push(audio_tag.to_string());
        }
        if let Some(txt) = user_text {
            user_parts.push(txt.to_string());
        }
        let user_content = user_parts.join("\n");

        let mode_prefill = if speak {
            Some("<|mixed_start|>")
        } else {
            Some("<think></think>")
        };
        let (prefix_prompt, suffix_prompt) =
            format_chat_prompt_parts(sys, Some(&user_content), &all_tools, mode_prefill);

        let kv_snapshot = self.kv_memory.read().ok().and_then(|g| g.clone());
        let kv_gen = if kv_snapshot.is_some() {
            self.kv_memory_generation.load(Ordering::Relaxed)
        } else {
            0
        };
        let gen = run_generation_on_loaded(
            loaded,
            &prefix_prompt,
            &suffix_prompt,
            samples.as_deref(),
            if has_image { image_bytes } else { None },
            384,
            None,
            !speak,
            true,
            vocabulary,
            kv_snapshot.as_ref(),
            kv_gen,
        )?;

        let (cleaned_text, calls) = parse_lfm3_tool_calls(&gen.text);

        if let Some(first_call) = calls.into_iter().next() {
            if first_call.name == "escalate_to_heavy_llm" {
                let reason = first_call
                    .arguments
                    .get("reason")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Complex reasoning or external context requested")
                    .to_string();
                let refined = first_call
                    .arguments
                    .get("refined_query")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .or_else(|| text_prompt.map(|s| s.trim().to_string()));

                return Ok(OmniRouteResponse {
                    decision: "escalate".to_string(),
                    text: String::new(),
                    transcript: refined.clone(),
                    refined_query: refined,
                    reason,
                    tool_name: None,
                    tool_arguments: None,
                    complexity_score: 0.85,
                    wav_base64: None,
                    latency_ms: started.elapsed().as_millis() as u64,
                });
            }

            let map: serde_json::Map<String, Value> = first_call.arguments.into_iter().collect();
            return Ok(OmniRouteResponse {
                decision: "tool_call".to_string(),
                text: sanitize_model_text(&cleaned_text),
                transcript: text_prompt.map(|s| s.trim().to_string()),
                refined_query: None,
                reason: format!("Model invoked tool `{}`", first_call.name),
                tool_name: Some(first_call.name),
                tool_arguments: Some(map),
                complexity_score: 0.5,
                wav_base64: None,
                latency_ms: started.elapsed().as_millis() as u64,
            });
        }

        let answer = sanitize_model_text(&cleaned_text);
        let mut wav_b64: Option<String> = None;
        if speak {
            if !gen.audio_frames.is_empty() {
                let wave = decode_codec_frames(loaded, &gen.audio_frames)?;
                wav_b64 = Some(base64_encode(&encode_pcm_to_wav_24k(&wave)));
            } else if !answer.is_empty() {
                // Fallback direct TTS synthesis if the model replied text-only without <|mixed_start|>.
                let tts_sys = format!(
                    "Perform TTS in American English using a {} voice.",
                    normalize_voice(voice)
                );
                let (tts_prefix, tts_suffix) =
                    format_chat_prompt_parts(&tts_sys, Some(&answer), &[], Some("<|audio_start|>"));
                if let Ok(tts_gen) = run_generation_on_loaded(
                    loaded,
                    &tts_prefix,
                    &tts_suffix,
                    None,
                    None,
                    384,
                    Some(GenMode::Audio),
                    false,
                    false,
                    &[],
                    None,
                    0,
                ) {
                    if !tts_gen.audio_frames.is_empty() {
                        if let Ok(wave) = decode_codec_frames(loaded, &tts_gen.audio_frames) {
                            wav_b64 = Some(base64_encode(&encode_pcm_to_wav_24k(&wave)));
                        }
                    }
                }
            }
        }

        let score = text_prompt
            .map(|t| assess_query_complexity(t, has_active_context).score)
            .unwrap_or(0.15);
        loaded.last_used = Instant::now();
        self.sync_status_cache(&guard);

        Ok(OmniRouteResponse {
            decision: "answered_locally".to_string(),
            text: answer,
            transcript: text_prompt.map(|s| s.trim().to_string()),
            refined_query: None,
            reason: format!("Handled directly by {active_provider}"),
            tool_name: None,
            tool_arguments: None,
            complexity_score: score,
            wav_base64: wav_b64,
            latency_ms: started.elapsed().as_millis() as u64,
        })
    }

    fn ensure_loaded<'a>(
        slot: &'a mut Option<LoadedModel>,
        models: &ModelManager,
    ) -> Result<&'a mut LoadedModel, Lfm3AudioError> {
        if slot.is_none() {
            let (provider_id, model_dir, installed) = models.preferred_lfm3_bundle();
            if !installed {
                let missing = models.missing_lfm3_files(provider_id);
                return Err(Lfm3AudioError::NotInstalled(format!(
                    "missing {} file(s) in {}",
                    missing.len(),
                    model_dir.display()
                )));
            }
            let loaded = load_onnx_bundle(provider_id, &model_dir)?;
            *slot = Some(loaded);
        }
        Ok(slot.as_mut().expect("loaded model initialized"))
    }
}

fn ort_env() -> Result<&'static ort::environment::Environment, Lfm3AudioError> {
    static ENV: OnceLock<Result<ort::environment::Environment, String>> = OnceLock::new();
    let res = ENV.get_or_init(|| {
        ort::init()
            .with_name("omnicadence-lfm3-audio")
            .build()
            .map_err(|e| e.to_string())
    });
    match res {
        Ok(env) => Ok(env),
        Err(msg) => Err(Lfm3AudioError::Onnx(msg.clone())),
    }
}

fn build_session(path: &Path) -> Result<Session, Lfm3AudioError> {
    let env = ort_env()?;
    let threads = std::thread::available_parallelism()
        .map(|n| n.get().min(8))
        .unwrap_or(4);
    let builder = Session::builder(env)
        .map_err(|e| Lfm3AudioError::Onnx(format!("builder {}: {e}", path.display())))?;
    let builder = builder
        .with_auto_device(ort::session::builder::AutoDevicePolicy::PreferCPU)
        .map_err(|e| Lfm3AudioError::Onnx(format!("auto_device {}: {e}", path.display())))?;
    let builder = builder
        .with_optimization_level(GraphOptimizationLevel::Level3)
        .map_err(|e| Lfm3AudioError::Onnx(format!("opt {}: {e}", path.display())))?;
    let builder = builder
        .with_intra_threads(threads)
        .map_err(|e| Lfm3AudioError::Onnx(format!("threads {}: {e}", path.display())))?;
    let builder = builder
        .with_inter_threads(1)
        .map_err(|e| Lfm3AudioError::Onnx(format!("inter_threads {}: {e}", path.display())))?;
    let builder = builder
        .with_memory_pattern(true)
        .map_err(|e| Lfm3AudioError::Onnx(format!("mem_pattern {}: {e}", path.display())))?;
    let mut builder = builder
        .with_config_entry("session.set_denormal_as_zero", "1")
        .map_err(|e| Lfm3AudioError::Onnx(format!("config {}: {e}", path.display())))?;
    builder
        .commit_from_file(path)
        .map_err(|e| Lfm3AudioError::Onnx(format!("load {}: {e}", path.display())))
}

fn load_tokenizer_compat(path: &Path) -> Result<Tokenizer, Lfm3AudioError> {
    if let Ok(tok) = tokenizers::from_json_file(path) {
        return Ok(tok);
    }
    let raw = std::fs::read_to_string(path)
        .map_err(|e| Lfm3AudioError::Tokenizer(format!("read {}: {e}", path.display())))?;
    let canonical = tokenizers::canonicalize_str(&raw)
        .map_err(|e| Lfm3AudioError::Tokenizer(format!("canonicalize {}: {e}", path.display())))?;
    tokenizers::from_json(&canonical).map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))
}

fn build_decoder_metadata(decoder: &Session, audio_feat_dim: usize) -> Result<DecoderMetadata, Lfm3AudioError> {
    let mut input_plan: Vec<(String, DecoderInputSlot)> = Vec::new();
    let mut cache_name_to_slot: HashMap<String, usize> = HashMap::new();
    let mut cache_slot_names: Vec<String> = Vec::new();
    let mut cache_slot_is_f16: Vec<bool> = Vec::new();
    let mut next_cache_slot = 0usize;

    for inlet in decoder.inputs() {
        let name = inlet.name().to_string();
        let slot = match name.as_str() {
            "input_ids" => DecoderInputSlot::InputIds,
            "attention_mask" => DecoderInputSlot::AttentionMask,
            "position_ids" => DecoderInputSlot::PositionIds,
            "logits_to_keep" => DecoderInputSlot::LogitsToKeep,
            "audio_features" => DecoderInputSlot::AudioFeatures,
            "audio_out_codes" => DecoderInputSlot::AudioOutCodes,
            "image_features" => DecoderInputSlot::ImageFeatures,
            "video_features" => DecoderInputSlot::VideoFeatures,
            _ => {
                let idx = next_cache_slot;
                next_cache_slot += 1;
                let is_f16 = matches!(
                    inlet.dtype(),
                    ValueType::Tensor {
                        ty: TensorElementType::Float16,
                        ..
                    }
                );
                cache_slot_names.push(name.clone());
                cache_slot_is_f16.push(is_f16);
                cache_name_to_slot.insert(name.clone(), idx);
                DecoderInputSlot::Cache(idx)
            }
        };
        input_plan.push((name, slot));
    }

    let mut global_kv_slots: Vec<(usize, usize, usize)> = Vec::new();
    for &layer_idx in &LFM3_GLOBAL_ATTN_LAYERS {
        let k_name = format!("past_key_values.{layer_idx}.key");
        let v_name = format!("past_key_values.{layer_idx}.value");
        if let (Some(&k_slot), Some(&v_slot)) = (
            cache_name_to_slot.get(&k_name),
            cache_name_to_slot.get(&v_name),
        ) {
            global_kv_slots.push((layer_idx, k_slot, v_slot));
        }
    }
    let mut swa_kv_slots: Vec<(usize, usize, usize)> = Vec::new();
    for &layer_idx in &TITANS_LFM3_SWA_LAYERS {
        let k_name = format!("past_key_values.{layer_idx}.key");
        let v_name = format!("past_key_values.{layer_idx}.value");
        if let (Some(&k_slot), Some(&v_slot)) = (
            cache_name_to_slot.get(&k_name),
            cache_name_to_slot.get(&v_name),
        ) {
            swa_kv_slots.push((layer_idx, k_slot, v_slot));
        }
    }

    let hidden_dim = decoder
        .outputs()
        .iter()
        .find(|o| o.name() == "hidden_states")
        .and_then(|o| match o.dtype() {
            ValueType::Tensor { shape, .. } => shape.last().copied().filter(|&d| d > 0),
            _ => None,
        })
        .unwrap_or(2048) as usize;
    let present_to_cache_slot: Vec<(String, usize)> = decoder
        .outputs()
        .iter()
        .filter_map(|o| {
            let name = o.name();
            let past = cache_input_name(name)?;
            let slot = *cache_name_to_slot.get(&past)?;
            Some((name.to_string(), slot))
        })
        .collect();

    let keep_one_tensor = Tensor::from_array(([1usize], vec![1_i64]))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let empty_audio_features = Tensor::from_array(([0usize, audio_feat_dim], Vec::<f32>::new()))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let empty_image_features = Tensor::from_array(([0usize, hidden_dim], Vec::<f32>::new()))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let empty_video_features = Tensor::from_array(([0usize, hidden_dim], Vec::<f32>::new()))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let empty_audio_out_codes = Tensor::from_array(([0usize, NUM_CODEBOOKS], Vec::<i64>::new()))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;

    Ok(DecoderMetadata {
        input_plan,
        cache_slot_count: next_cache_slot,
        cache_slot_names,
        cache_slot_is_f16,
        global_kv_slots,
        swa_kv_slots,
        hidden_dim,
        present_to_cache_slot,
        keep_one_tensor,
        empty_audio_features,
        empty_image_features,
        empty_video_features,
        empty_audio_out_codes,
    })
}

fn load_onnx_bundle(provider_id: &str, model_dir: &Path) -> Result<LoadedModel, Lfm3AudioError> {
    let t0 = Instant::now();
    let onnx_dir = model_dir.join("onnx");
    let is_omni = onnx_dir.join("vision_encoder_q8.onnx").is_file();
    // Load ONLY decoder_q4 + tokenizer eagerly; audio_encoder (487 MB), vision_encoder_q8 (196 MB),
    // depth_decoder (320 MB), and codec_decoder (171 MB) load lazily on first modality use.
    let decoder = build_session(&onnx_dir.join("decoder_q4.onnx"))?;
    let tokenizer = load_tokenizer_compat(&model_dir.join("tokenizer.json"))?;
    let mel_filters = build_slaney_mel_filters(MEL_N_FFT, MEL_BINS, MEL_SAMPLE_RATE as f64);
    let sparse_mel_filters = build_sparse_mel_filters(&mel_filters, MEL_BINS, MEL_N_FFT / 2 + 1);

    let audio_feat_dim = decoder
        .inputs()
        .iter()
        .find(|i| i.name() == "audio_features")
        .and_then(|i| match i.dtype() {
            ValueType::Tensor { shape, .. } => shape.last().copied().filter(|&d| d > 0),
            _ => None,
        })
        .unwrap_or(if is_omni { 2048 } else { ENCODER_HIDDEN as i64 }) as usize;
    let decoder_meta = build_decoder_metadata(&decoder, audio_feat_dim)?;

    let now = Instant::now();
    Ok(LoadedModel {
        provider_id: provider_id.to_string(),
        model_dir: model_dir.to_path_buf(),
        is_omni,
        audio_feat_dim,
        audio_encoder: None,
        vision_encoder: None,
        decoder,
        decoder_meta,
        prefix_cache: PrefixStateCache::default(),
        depth_decoder: None,
        codec_decoder: None,
        tokenizer,
        sparse_mel_filters,
        last_used: now,
        load_time_ms: t0.elapsed().as_millis() as u64,
    })
}

fn ensure_audio_encoder(model: &mut LoadedModel) -> Result<(), Lfm3AudioError> {
    if model.audio_encoder.is_none() {
        let audio_path = model.model_dir.join("onnx/audio_encoder.onnx");
        if !audio_path.is_file() {
            return Err(Lfm3AudioError::NotInstalled(format!(
                "missing audio encoder at {}",
                audio_path.display()
            )));
        }
        model.audio_encoder = Some(build_session(&audio_path)?);
    }
    Ok(())
}

fn ensure_vision_encoder(model: &mut LoadedModel) -> Result<(), Lfm3AudioError> {
    if model.vision_encoder.is_none() {
        let vision_path = model.model_dir.join("onnx/vision_encoder_q8.onnx");
        if !vision_path.is_file() {
            return Err(Lfm3AudioError::NotInstalled(format!(
                "missing vision encoder at {}",
                vision_path.display()
            )));
        }
        model.vision_encoder = Some(build_session(&vision_path)?);
    }
    Ok(())
}

fn ensure_depth_decoder(model: &mut LoadedModel) -> Result<(), Lfm3AudioError> {
    if model.depth_decoder.is_none() {
        let depth_path = model.model_dir.join("onnx/depth_decoder.onnx");
        if !depth_path.is_file() {
            return Err(Lfm3AudioError::NotInstalled(format!(
                "missing depth decoder at {}",
                depth_path.display()
            )));
        }
        model.depth_decoder = Some(build_session(&depth_path)?);
    }
    Ok(())
}

fn ensure_codec_decoder(model: &mut LoadedModel) -> Result<(), Lfm3AudioError> {
    if model.codec_decoder.is_none() {
        let codec_path = model.model_dir.join("onnx/codec_decoder.onnx");
        if !codec_path.is_file() {
            return Err(Lfm3AudioError::NotInstalled(format!(
                "missing codec decoder at {}",
                codec_path.display()
            )));
        }
        model.codec_decoder = Some(build_session(&codec_path)?);
    }
    Ok(())
}

pub fn smart_resize_lfm3(height: usize, width: usize) -> Result<(usize, usize), Lfm3AudioError> {
    if height == 0 || width == 0 {
        return Err(Lfm3AudioError::InvalidArgument(
            "image dimensions must be non-zero".to_string(),
        ));
    }
    let factor = VISION_PATCH_SIZE * VISION_MERGE_SIZE; // 32
    let mut h_bar = ((height as f64 / factor as f64).round() as usize).max(1) * factor;
    let mut w_bar = ((width as f64 / factor as f64).round() as usize).max(1) * factor;
    let pixels = h_bar * w_bar;
    if pixels > VISION_MAX_PIXELS {
        let beta = ((height * width) as f64 / VISION_MAX_PIXELS as f64).sqrt();
        h_bar = (((height as f64 / beta / factor as f64).floor() as usize).max(1)) * factor;
        w_bar = (((width as f64 / beta / factor as f64).floor() as usize).max(1)) * factor;
    } else if pixels < VISION_MIN_PIXELS {
        let beta = (VISION_MIN_PIXELS as f64 / (height * width) as f64).sqrt();
        h_bar = (((height as f64 * beta / factor as f64).ceil() as usize).max(1)) * factor;
        w_bar = (((width as f64 * beta / factor as f64).ceil() as usize).max(1)) * factor;
    }
    Ok((h_bar, w_bar))
}

pub fn encode_image_bytes_to_lfm3_patches(
    image_bytes: &[u8],
) -> Result<(Vec<f32>, usize, usize), Lfm3AudioError> {
    let decoded = image::load_from_memory(image_bytes)
        .map_err(|e| Lfm3AudioError::InvalidArgument(format!("invalid image bytes: {e}")))?;
    let rgb = decoded.to_rgb8();
    let (orig_w, orig_h) = rgb.dimensions();
    let (target_h, target_w) = smart_resize_lfm3(orig_h as usize, orig_w as usize)?;
    let resized = if target_w as u32 == orig_w && target_h as u32 == orig_h {
        rgb
    } else {
        image::imageops::resize(&rgb, target_w as u32, target_h as u32, FilterType::Triangle)
    };

    let grid_h = target_h / VISION_PATCH_SIZE;
    let grid_w = target_w / VISION_PATCH_SIZE;
    let gh_blocks = grid_h / VISION_MERGE_SIZE;
    let gw_blocks = grid_w / VISION_MERGE_SIZE;
    let patch_dim = 3 * VISION_TEMPORAL_PATCH * VISION_PATCH_SIZE * VISION_PATCH_SIZE; // 1536
    let mut out = Vec::with_capacity(gh_blocks * gw_blocks * VISION_MERGE_SIZE * VISION_MERGE_SIZE * patch_dim);
    let raw = resized.as_raw();

    for bh in 0..gh_blocks {
        for bw in 0..gw_blocks {
            for mh in 0..VISION_MERGE_SIZE {
                for mw in 0..VISION_MERGE_SIZE {
                    for c in 0..3usize {
                        for _t in 0..VISION_TEMPORAL_PATCH {
                            for ph in 0..VISION_PATCH_SIZE {
                                let y = (bh * VISION_MERGE_SIZE + mh) * VISION_PATCH_SIZE + ph;
                                let x_base = (bw * VISION_MERGE_SIZE + mw) * VISION_PATCH_SIZE;
                                for pw in 0..VISION_PATCH_SIZE {
                                    let x = x_base + pw;
                                    let idx = (y * target_w + x) * 3 + c;
                                    let norm = (raw[idx] as f32 / 127.5) - 1.0;
                                    out.push(norm);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Ok((out, gh_blocks, gw_blocks))
}

struct GeneratedOutput {
    text: String,
    audio_frames: Vec<[i64; NUM_CODEBOOKS]>,
}

#[allow(clippy::too_many_arguments)]
fn run_generation_on_loaded(
    model: &mut LoadedModel,
    prefix_prompt: &str,
    suffix_prompt: &str,
    audio_samples_16k: Option<&[f32]>,
    image_bytes: Option<&[u8]>,
    max_new_tokens: usize,
    explicit_mode: Option<GenMode>,
    suppress_mixed: bool,
    suppress_audio_out: bool,
    vocabulary: &[String],
    kv_memory: Option<&GlobalKvMemoryBank>,
    kv_gen: u64,
) -> Result<GeneratedOutput, Lfm3AudioError> {
    // 1a. Lazy-load audio_encoder and encode audio if present -> audio_features [n_audio_tokens, audio_feat_dim]
    let (audio_features, n_audio_tokens) = if let Some(samples) = audio_samples_16k {
        ensure_audio_encoder(model)?;
        let (mel_data, mel_frames) = compute_log_mel_sparse(samples, &model.sparse_mel_filters);
        let input_tensor = Tensor::from_array(([1usize, MEL_BINS, mel_frames], mel_data))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
        let audio_encoder = model
            .audio_encoder
            .as_mut()
            .expect("audio_encoder initialized");
        let outputs = audio_encoder
            .run(vec![(Cow::Borrowed("input_features"), SessionInputValue::from(input_tensor))])
            .map_err(|e| Lfm3AudioError::Onnx(format!("audio_encoder: {e}")))?;
        let feat_val = outputs
            .get("audio_features")
            .ok_or_else(|| Lfm3AudioError::Onnx("audio_encoder missing audio_features".to_string()))?;
        let (shape, slice) = feat_val
            .try_extract_tensor::<f32>()
            .map_err(|e| Lfm3AudioError::Onnx(format!("audio_features extract: {e}")))?;
        let tokens = shape.first().copied().unwrap_or(0).max(0) as usize;
        (slice.to_vec(), tokens)
    } else {
        (Vec::new(), 0)
    };

    // 1b. Lazy-load vision_encoder_q8 and encode image if supplied
    let (image_features, n_image_tokens) = if let Some(img_raw) = image_bytes {
        ensure_vision_encoder(model)?;
        let (patch_data, gh_blocks, gw_blocks) = encode_image_bytes_to_lfm3_patches(img_raw)?;
        let vision = model
            .vision_encoder
            .as_mut()
            .expect("vision_encoder initialized");
        let patch_dim = 3 * VISION_TEMPORAL_PATCH * VISION_PATCH_SIZE * VISION_PATCH_SIZE;
        let pixel_tensor = Tensor::from_array((
            [gh_blocks, gw_blocks, VISION_MERGE_SIZE, VISION_MERGE_SIZE, patch_dim],
            patch_data,
        ))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
        let outputs = vision
            .run(vec![(Cow::Borrowed("pixel_values"), SessionInputValue::from(pixel_tensor))])
            .map_err(|e| Lfm3AudioError::Onnx(format!("vision_encoder: {e}")))?;
        let feat_val = outputs
            .get("image_features")
            .ok_or_else(|| Lfm3AudioError::Onnx("vision_encoder missing image_features".to_string()))?;
        let (shape, slice) = feat_val
            .try_extract_tensor::<f32>()
            .map_err(|e| Lfm3AudioError::Onnx(format!("image_features extract: {e}")))?;
        let tokens = shape.first().copied().unwrap_or(0).max(0) as usize;
        (slice.to_vec(), tokens)
    } else {
        (Vec::new(), 0)
    };

    // 2. Tokenize static prefix and dynamic suffix separately so the static system+tools prefix
    //    can be restored directly from `model.prefix_cache` without re-running ONNX prefill.
    let encode_opts = EncodeOptions::no_specials();
    let prefix_ids: Vec<i64> = if prefix_prompt.is_empty() {
        Vec::new()
    } else {
        let enc = model
            .tokenizer
            .encode(prefix_prompt, &encode_opts)
            .wait()
            .map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))?;
        enc.first()
            .map(|e| e.ids().iter().map(|t| t.id() as i64).collect())
            .unwrap_or_default()
    };

    let suffix_enc = model
        .tokenizer
        .encode(suffix_prompt, &encode_opts)
        .wait()
        .map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))?;
    let raw_suffix_ids = suffix_enc
        .first()
        .ok_or_else(|| Lfm3AudioError::Tokenizer("tokenizer returned empty encoding".to_string()))?
        .ids();

    let mut suffix_ids: Vec<i64> =
        Vec::with_capacity(raw_suffix_ids.len() + n_audio_tokens + n_image_tokens);
    let mut replaced_clips = 0usize;
    let mut replaced_images = 0usize;
    for tok in raw_suffix_ids {
        let tid = tok.id() as i64;
        if tid == TOK_AUDIO {
            if n_audio_tokens == 0 {
                return Err(Lfm3AudioError::InvalidAudio(
                    "prompt contains <|audio|> but no audio was supplied".to_string(),
                ));
            }
            for _ in 0..n_audio_tokens {
                suffix_ids.push(TOK_AUDIO);
            }
            replaced_clips += 1;
        } else if tid == TOK_IMAGE {
            if n_image_tokens == 0 {
                return Err(Lfm3AudioError::InvalidArgument(
                    "prompt contains <|image|> but no image was supplied".to_string(),
                ));
            }
            for _ in 0..n_image_tokens {
                suffix_ids.push(TOK_IMAGE);
            }
            replaced_images += 1;
        } else {
            suffix_ids.push(tid);
        }
    }
    if n_audio_tokens > 0 && replaced_clips == 0 {
        return Err(Lfm3AudioError::InvalidArgument(
            "audio supplied without <|audio|> placeholder".to_string(),
        ));
    }
    if n_image_tokens > 0 && replaced_images == 0 {
        return Err(Lfm3AudioError::InvalidArgument(
            "image supplied without <|image|> placeholder".to_string(),
        ));
    }

    // 3. Initial generation mode
    let mut mode = match explicit_mode {
        Some(m) => {
            match m {
                GenMode::Audio if suffix_ids.last().copied() != Some(TOK_AUDIO_START) => {
                    suffix_ids.push(TOK_AUDIO_START);
                }
                GenMode::Interleaved if suffix_ids.last().copied() != Some(TOK_MIXED_START) => {
                    suffix_ids.push(TOK_MIXED_START);
                }
                _ => {}
            }
            m
        }
        None => match suffix_ids.last().copied() {
            Some(TOK_AUDIO_START) | Some(TOK_AUDIO_OUT) => GenMode::Audio,
            Some(TOK_MIXED_START) => GenMode::Interleaved,
            _ => GenMode::Text,
        },
    };

    // 4. Build optional deterministic vocabulary prefix-trie biaser and suppress list
    let mut vocab_trie = VocabTrieBiaser::from_terms(&model.tokenizer, vocabulary);
    let mut suppress: Vec<i64> = vec![TOK_AUDIO, TOK_AUDIO_OUT, TOK_PAD];
    if suppress_mixed {
        suppress.push(TOK_MIXED_START);
    }
    if suppress_audio_out {
        suppress.push(TOK_AUDIO_START);
    }

    // 5. Restore or prime the static system+tools prefix KV/conv cache
    //    (optionally seeded with persisted 6-layer Global-KV episodic memory!).
    let audio_feat_dim = model.audio_feat_dim;
    let mem_past_len = kv_memory.map_or(0, |b| b.past_seq_len);
    let mut past_len: usize = 0;
    let mut caches = if !prefix_ids.is_empty() {
        if let Some(restored) = model.prefix_cache.restore(kv_gen, &prefix_ids)? {
            past_len = mem_past_len + prefix_ids.len();
            restored
        } else {
            let mut fresh = match kv_memory {
                Some(bank) if bank.past_seq_len > 0 => {
                    seed_global_kv_caches(&model.decoder, &model.decoder_meta, bank)?
                }
                _ => init_decoder_caches(&model.decoder, &model.decoder_meta)?,
            };
            let _ = run_decoder_step(
                &mut model.decoder,
                &model.decoder_meta,
                &mut fresh,
                &prefix_ids,
                mem_past_len,
                &[],
                0,
                audio_feat_dim,
                &[],
                0,
                &[],
                false,
                None,
            )?;
            model.prefix_cache.insert(kv_gen, prefix_ids.clone(), &fresh)?;
            past_len = mem_past_len + prefix_ids.len();
            fresh
        }
    } else {
        match kv_memory {
            Some(bank) if bank.past_seq_len > 0 => {
                past_len = bank.past_seq_len;
                seed_global_kv_caches(&model.decoder, &model.decoder_meta, bank)?
            }
            _ => init_decoder_caches(&model.decoder, &model.decoder_meta)?,
        }
    };

    // 6. Prefill ONLY the dynamic suffix (user turn + audio/image + assistant prefill)
    let needs_hidden_states = !suppress_audio_out || mode != GenMode::Text;
    let initial_bonuses = vocab_trie
        .as_mut()
        .map(|t| t.next_bonuses())
        .unwrap_or(&[]);
    let prefill_out = run_decoder_step(
        &mut model.decoder,
        &model.decoder_meta,
        &mut caches,
        &suffix_ids,
        past_len,
        &audio_features,
        n_audio_tokens,
        audio_feat_dim,
        &image_features,
        n_image_tokens,
        &[],
        needs_hidden_states,
        Some(GreedySampleSpec {
            suppress: &suppress,
            bonuses: initial_bonuses,
        }),
    )?;
    past_len += suffix_ids.len();
    let mut next_sampled_tok = prefill_out.sampled_token;
    let mut last_hidden = prefill_out.last_hidden;

    // 7. Generation loop (zero-copy greedy argmax + indexed cache slots)
    let mut text_tokens: Vec<u32> = Vec::new();
    let mut audio_frames: Vec<[i64; NUM_CODEBOOKS]> = Vec::new();
    let mut audio_history: VecDeque<[i64; NUM_CODEBOOKS]> = VecDeque::with_capacity(128);

    let mut rng_state: u64 = 0x9E37_79B9_7F4A_7C15 ^ loaded_seed_mix(&suffix_ids);
    let mut slots_left = INTERLEAVED_N_TEXT;
    let mut speaking = false;
    let mut text_done = false;

    for step in 0..max_new_tokens {
        let interleaving = mode == GenMode::Interleaved;
        let next_ids: [i64; 1];
        let mut next_codes: Vec<[i64; NUM_CODEBOOKS]> = Vec::new();
        let mut finished = false;

        if mode == GenMode::Audio || (interleaving && speaking) {
            ensure_depth_decoder(model)?;
            let depth = model
                .depth_decoder
                .as_mut()
                .expect("depth_decoder initialized");
            let frame = sample_audio_frame(
                depth,
                &last_hidden,
                &audio_history,
                &mut rng_state,
            )?;
            let is_eos = frame[0] == AUDIO_EOS_CODE;
            if is_eos {
                mode = GenMode::Text;
            } else {
                if audio_history.len() >= 128 {
                    audio_history.pop_front();
                }
                audio_history.push_back(frame);
                audio_frames.push(frame);
            }
            next_ids = [TOK_AUDIO_OUT];
            next_codes.push(frame);
            if mode == GenMode::Text && explicit_mode == Some(GenMode::Audio) {
                finished = true;
            }
        } else {
            let tok = next_sampled_tok;
            if let Some(trie) = vocab_trie.as_mut() {
                trie.advance(tok);
            }

            if tok == TOK_TEXT_END {
                if interleaving {
                    text_done = true;
                    speaking = true;
                } else {
                    finished = true;
                }
            } else if tok == TOK_IM_END {
                finished = true;
            } else if !interleaving && tok == TOK_AUDIO_START {
                mode = GenMode::Audio;
            } else if !interleaving && tok == TOK_MIXED_START {
                mode = GenMode::Interleaved;
                slots_left = INTERLEAVED_N_TEXT;
                speaking = false;
                text_done = false;
            } else if tok >= 0 {
                text_tokens.push(tok as u32);
            }
            next_ids = [tok];
        }

        if interleaving && !text_done {
            slots_left = slots_left.saturating_sub(1);
            if slots_left == 0 {
                speaking = !speaking;
                slots_left = if speaking {
                    INTERLEAVED_N_AUDIO
                } else {
                    INTERLEAVED_N_TEXT
                };
            }
        }

        if finished || step + 1 == max_new_tokens {
            break;
        }

        let step_needs_hidden = !suppress_audio_out || mode != GenMode::Text;
        let next_will_sample_text = !(mode == GenMode::Audio || (interleaving && speaking));
        let bonuses = if next_will_sample_text {
            vocab_trie
                .as_mut()
                .map(|t| t.next_bonuses())
                .unwrap_or(&[])
        } else {
            &[]
        };
        let step_out = run_decoder_step(
            &mut model.decoder,
            &model.decoder_meta,
            &mut caches,
            &next_ids,
            past_len,
            &[],
            0,
            audio_feat_dim,
            &[],
            0,
            &next_codes,
            step_needs_hidden,
            if next_will_sample_text {
                Some(GreedySampleSpec {
                    suppress: &suppress,
                    bonuses,
                })
            } else {
                None
            },
        )?;
        past_len += 1;
        next_sampled_tok = step_out.sampled_token;
        last_hidden = step_out.last_hidden;
    }

    let decoded = model
        .tokenizer
        .decode(&text_tokens, true)
        .map_err(|e| Lfm3AudioError::Tokenizer(e.to_string()))?;

    Ok(GeneratedOutput {
        text: decoded,
        audio_frames,
    })
}

struct GreedySampleSpec<'a> {
    suppress: &'a [i64],
    bonuses: &'a [(usize, f32)],
}

struct DecoderStepOutput {
    sampled_token: i64,
    last_hidden: Vec<f32>,
}

fn cache_input_name(output_name: &str) -> Option<String> {
    if let Some(rest) = output_name.strip_prefix("present_conv.") {
        return Some(format!("past_conv.{rest}"));
    }
    if let Some(rest) = output_name.strip_prefix("present.") {
        return Some(format!("past_key_values.{rest}"));
    }
    None
}

fn init_decoder_caches(
    session: &Session,
    meta: &DecoderMetadata,
) -> Result<Vec<Option<DynValue>>, Lfm3AudioError> {
    let mut slots: Vec<Option<DynValue>> = (0..meta.cache_slot_count).map(|_| None).collect();
    let mut name_to_slot: HashMap<&str, usize> = HashMap::with_capacity(meta.cache_slot_count);
    for (name, slot) in &meta.input_plan {
        if let DecoderInputSlot::Cache(idx) = slot {
            name_to_slot.insert(name.as_str(), *idx);
        }
    }

    for inlet in session.inputs() {
        let name = inlet.name();
        let Some(&slot_idx) = name_to_slot.get(name) else {
            continue;
        };
        if !name.starts_with("past") {
            continue;
        }
        let ValueType::Tensor {
            ty,
            shape,
            dimension_symbols,
        } = inlet.dtype()
        else {
            continue;
        };

        let mut dims: Vec<usize> = Vec::with_capacity(shape.len());
        for (idx, &dim) in shape.iter().enumerate() {
            if dim >= 0 {
                dims.push(dim as usize);
            } else {
                let sym = dimension_symbols
                    .get(idx)
                    .map(|s| s.to_ascii_lowercase())
                    .unwrap_or_default();
                if sym.contains("sequence") || sym.contains("seq") || idx == 2 {
                    dims.push(0);
                } else {
                    dims.push(1);
                }
            }
        }
        if !dims.is_empty() {
            dims[0] = 1;
        }
        let elem_count: usize = dims.iter().product();
        let dyn_val = match ty {
            TensorElementType::Float32 => Tensor::from_array((dims, vec![0.0_f32; elem_count]))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?
                .into_dyn(),
            TensorElementType::Float16 => {
                Tensor::from_array((dims, vec![f16::ZERO; elem_count]))
                    .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?
                    .into_dyn()
            }
            TensorElementType::Int64 => Tensor::from_array((dims, vec![0_i64; elem_count]))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?
                .into_dyn(),
            other => {
                return Err(Lfm3AudioError::Onnx(format!(
                    "unsupported cache dtype {other:?} for {name}"
                )));
            }
        };
        slots[slot_idx] = Some(dyn_val);
    }
    Ok(slots)
}

fn extract_tensor_to_f16_kv(val: &DynValue) -> Result<(usize, usize, usize, Vec<u16>), Lfm3AudioError> {
    match val.dtype() {
        ValueType::Tensor {
            ty: TensorElementType::Float32,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f32>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            if shape.len() != 4 {
                return Err(Lfm3AudioError::Onnx(format!(
                    "expected 4D KV tensor [1, H, T, D], got {:?}",
                    shape
                )));
            }
            let h = shape[1].max(0) as usize;
            let t = shape[2].max(0) as usize;
            let d = shape[3].max(0) as usize;
            let bits = data.iter().map(|&v| f16::from_f32(v).to_bits()).collect();
            Ok((h, t, d, bits))
        }
        ValueType::Tensor {
            ty: TensorElementType::Float16,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f16>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            if shape.len() != 4 {
                return Err(Lfm3AudioError::Onnx(format!(
                    "expected 4D f16 KV tensor [1, H, T, D], got {:?}",
                    shape
                )));
            }
            let h = shape[1].max(0) as usize;
            let t = shape[2].max(0) as usize;
            let d = shape[3].max(0) as usize;
            let bits = data.iter().map(|v| v.to_bits()).collect();
            Ok((h, t, d, bits))
        }
        other => Err(Lfm3AudioError::Onnx(format!(
            "unsupported global KV dtype: {other:?}"
        ))),
    }
}

fn trim_kv_heads_f16(
    bits: &[u16],
    num_heads: usize,
    seq_len: usize,
    head_dim: usize,
    max_tokens: usize,
) -> (usize, Vec<u16>) {
    if seq_len <= max_tokens || max_tokens < 2 {
        return (seq_len, bits.to_vec());
    }
    let tail_keep = max_tokens - 1;
    let tail_start = seq_len - tail_keep;
    let mut out = Vec::with_capacity(num_heads * max_tokens * head_dim);
    for h in 0..num_heads {
        let head_base = h * seq_len * head_dim;
        // Preserve token 0 (BOS sink) + the most recent `tail_keep` tokens
        out.extend_from_slice(&bits[head_base..head_base + head_dim]);
        let tail_off = head_base + tail_start * head_dim;
        out.extend_from_slice(&bits[tail_off..tail_off + tail_keep * head_dim]);
    }
    (max_tokens, out)
}

fn extract_global_kv_bank(
    caches: &[Option<DynValue>],
    meta: &DecoderMetadata,
    fallback_seq_len: usize,
) -> Result<GlobalKvMemoryBank, Lfm3AudioError> {
    if meta.global_kv_slots.is_empty() {
        return Err(Lfm3AudioError::Onnx(format!(
            "decoder ONNX exposes no global KV slots among {:?} (cache slots: {:?})",
            LFM3_GLOBAL_ATTN_LAYERS, meta.cache_slot_names
        )));
    }
    let mut layers = Vec::with_capacity(meta.global_kv_slots.len());
    let mut effective_seq_len = fallback_seq_len.min(MAX_KV_MEMORY_TOKENS);
    for &(layer_idx, k_slot, v_slot) in &meta.global_kv_slots {
        let k_val = caches
            .get(k_slot)
            .and_then(|v| v.as_ref())
            .ok_or_else(|| Lfm3AudioError::Onnx(format!("missing global K cache for layer {layer_idx}")))?;
        let v_val = caches
            .get(v_slot)
            .and_then(|v| v.as_ref())
            .ok_or_else(|| Lfm3AudioError::Onnx(format!("missing global V cache for layer {layer_idx}")))?;

        let (kh, kt, kd, k_bits) = extract_tensor_to_f16_kv(k_val)?;
        let (vh, vt, vd, v_bits) = extract_tensor_to_f16_kv(v_val)?;
        if kh != vh || kt != vt || kd != vd {
            return Err(Lfm3AudioError::Onnx(format!(
                "layer {layer_idx} K/V shape mismatch: ({kh},{kt},{kd}) vs ({vh},{vt},{vd})"
            )));
        }
        let (trimmed_t, k_trim) = trim_kv_heads_f16(&k_bits, kh, kt, kd, MAX_KV_MEMORY_TOKENS);
        let (_, v_trim) = trim_kv_heads_f16(&v_bits, vh, vt, vd, MAX_KV_MEMORY_TOKENS);
        effective_seq_len = trimmed_t;
        layers.push(GlobalKvLayerSlice {
            layer_idx,
            num_kv_heads: kh,
            head_dim: kd,
            seq_len: trimmed_t,
            keys_f16: k_trim,
            values_f16: v_trim,
        });
    }
    Ok(GlobalKvMemoryBank {
        past_seq_len: effective_seq_len,
        layers,
    })
}

fn kv_bits_to_dyn_value(
    bits: &[u16],
    num_heads: usize,
    seq_len: usize,
    head_dim: usize,
    as_f16: bool,
) -> Result<DynValue, Lfm3AudioError> {
    let shape = [1usize, num_heads, seq_len, head_dim];
    if as_f16 {
        let data: Vec<f16> = bits.iter().map(|&b| f16::from_bits(b)).collect();
        Tensor::from_array((shape, data))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))
            .map(|t| t.into_dyn())
    } else {
        let data: Vec<f32> = bits.iter().map(|&b| f16::from_bits(b).to_f32()).collect();
        Tensor::from_array((shape, data))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))
            .map(|t| t.into_dyn())
    }
}

fn seed_global_kv_caches(
    session: &Session,
    meta: &DecoderMetadata,
    bank: &GlobalKvMemoryBank,
) -> Result<Vec<Option<DynValue>>, Lfm3AudioError> {
    let mut slots = init_decoder_caches(session, meta)?;
    let mut ref_heads = 4usize;
    let mut ref_dim = 128usize;
    for slice in &bank.layers {
        ref_heads = slice.num_kv_heads;
        ref_dim = slice.head_dim;
        if let Some(&(_, k_slot, v_slot)) = meta
            .global_kv_slots
            .iter()
            .find(|&&(idx, _, _)| idx == slice.layer_idx)
        {
            let k_f16 = meta.cache_slot_is_f16.get(k_slot).copied().unwrap_or(false);
            let v_f16 = meta.cache_slot_is_f16.get(v_slot).copied().unwrap_or(false);
            slots[k_slot] = Some(kv_bits_to_dyn_value(
                &slice.keys_f16,
                slice.num_kv_heads,
                slice.seq_len,
                slice.head_dim,
                k_f16,
            )?);
            slots[v_slot] = Some(kv_bits_to_dyn_value(
                &slice.values_f16,
                slice.num_kv_heads,
                slice.seq_len,
                slice.head_dim,
                v_f16,
            )?);
        }
    }
    // ONNX GroupQueryAttention requires dynamic SWA past caches to match `bank.past_seq_len`
    // (`total_sequence_length == past_sequence_length + kv_sequence_length`). Zero-fill SWA slots
    // in RAM without persisting them on disk (only the 6 global layers are stored in ember_kv_memory.bin).
    if bank.past_seq_len > 0 && !meta.swa_kv_slots.is_empty() {
        let zero_bits = vec![0u16; ref_heads * bank.past_seq_len * ref_dim];
        for &(_, k_slot, v_slot) in &meta.swa_kv_slots {
            let k_f16 = meta.cache_slot_is_f16.get(k_slot).copied().unwrap_or(false);
            let v_f16 = meta.cache_slot_is_f16.get(v_slot).copied().unwrap_or(false);
            slots[k_slot] = Some(kv_bits_to_dyn_value(
                &zero_bits,
                ref_heads,
                bank.past_seq_len,
                ref_dim,
                k_f16,
            )?);
            slots[v_slot] = Some(kv_bits_to_dyn_value(
                &zero_bits,
                ref_heads,
                bank.past_seq_len,
                ref_dim,
                v_f16,
            )?);
        }
    }
    Ok(slots)
}

fn save_kv_bank_atomic(bank: &GlobalKvMemoryBank, path: &Path) -> Result<(), Lfm3AudioError> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| Lfm3AudioError::Onnx(format!("create kv memory dir: {e}")))?;
    }
    let tmp = path.with_extension("bin.tmp");
    bank.save_to_path(&tmp)
        .map_err(|e| Lfm3AudioError::Onnx(format!("save kv memory tmp: {e}")))?;
    std::fs::rename(&tmp, path)
        .map_err(|e| Lfm3AudioError::Onnx(format!("rename kv memory file: {e}")))?;
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn run_decoder_step(
    decoder: &mut Session,
    meta: &DecoderMetadata,
    caches: &mut [Option<DynValue>],
    ids: &[i64],
    past_len: usize,
    audio_features: &[f32],
    audio_token_count: usize,
    audio_feat_dim: usize,
    image_features: &[f32],
    image_token_count: usize,
    audio_out_codes: &[[i64; NUM_CODEBOOKS]],
    need_hidden: bool,
    sample_spec: Option<GreedySampleSpec<'_>>,
) -> Result<DecoderStepOutput, Lfm3AudioError> {
    let seq_len = ids.len();
    let total_len = past_len + seq_len;

    let input_ids_val = Tensor::from_array(([1usize, seq_len], ids.to_vec()))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let attn_mask_val = Tensor::from_array(([1usize, total_len], vec![1_i64; total_len]))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let pos_vec: Vec<i64> = (past_len as i64..(past_len + seq_len) as i64).collect();
    let pos_val = Tensor::from_array(([1usize, seq_len], pos_vec))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;

    let dyn_audio = if audio_token_count > 0 {
        Some(
            Tensor::from_array(([audio_token_count, audio_feat_dim], audio_features.to_vec()))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?,
        )
    } else {
        None
    };
    let dyn_image = if image_token_count > 0 {
        Some(
            Tensor::from_array(([image_token_count, meta.hidden_dim], image_features.to_vec()))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?,
        )
    } else {
        None
    };
    let dyn_codes = if !audio_out_codes.is_empty() {
        let rows = audio_out_codes.len();
        let mut flat = Vec::with_capacity(rows * NUM_CODEBOOKS);
        for row in audio_out_codes {
            flat.extend_from_slice(row);
        }
        Some(
            Tensor::from_array(([rows, NUM_CODEBOOKS], flat))
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?,
        )
    } else {
        None
    };

    let mut feed: Vec<(Cow<'_, str>, SessionInputValue<'_>)> =
        Vec::with_capacity(meta.input_plan.len());
    for (name, slot) in &meta.input_plan {
        match slot {
            DecoderInputSlot::InputIds => {
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(&input_ids_val)));
            }
            DecoderInputSlot::AttentionMask => {
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(&attn_mask_val)));
            }
            DecoderInputSlot::PositionIds => {
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(&pos_val)));
            }
            DecoderInputSlot::LogitsToKeep => {
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(&meta.keep_one_tensor)));
            }
            DecoderInputSlot::AudioFeatures => {
                let t = dyn_audio.as_ref().unwrap_or(&meta.empty_audio_features);
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(t)));
            }
            DecoderInputSlot::AudioOutCodes => {
                let t = dyn_codes.as_ref().unwrap_or(&meta.empty_audio_out_codes);
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(t)));
            }
            DecoderInputSlot::ImageFeatures => {
                let t = dyn_image.as_ref().unwrap_or(&meta.empty_image_features);
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(t)));
            }
            DecoderInputSlot::VideoFeatures => {
                feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(&meta.empty_video_features)));
            }
            DecoderInputSlot::Cache(idx) => {
                if let Some(cached) = caches.get(*idx).and_then(|v| v.as_ref()) {
                    feed.push((Cow::Borrowed(name.as_str()), SessionInputValue::from(cached)));
                }
            }
        }
    }

    let mut outputs: SessionOutputs<'_> = decoder
        .run(feed)
        .map_err(|e| Lfm3AudioError::Onnx(format!("decoder step: {e}")))?;

    let sampled_token = if let Some(spec) = sample_spec {
        let logits_val = outputs
            .get("logits")
            .ok_or_else(|| Lfm3AudioError::Onnx("decoder missing logits".to_string()))?;
        sample_last_row_zero_copy(logits_val, spec.suppress, spec.bonuses)?
    } else {
        0
    };

    let last_hidden = if need_hidden {
        let hidden_val = outputs
            .get("hidden_states")
            .ok_or_else(|| Lfm3AudioError::Onnx("decoder missing hidden_states".to_string()))?;
        extract_last_row_as_f32(hidden_val)?
    } else {
        Vec::new()
    };

    for (present_key, slot_idx) in &meta.present_to_cache_slot {
        if let Some(val) = outputs.remove(present_key.as_str()) {
            caches[*slot_idx] = Some(val);
        }
    }

    Ok(DecoderStepOutput {
        sampled_token,
        last_hidden,
    })
}

/// Zero-copy greedy argmax over the final logits row with optional suppressed tokens and
/// deterministic vocabulary prefix-trie logit bonuses — avoids copying ~512 KB per token.
fn sample_last_row_zero_copy(
    val: &DynValue,
    suppress: &[i64],
    bonuses: &[(usize, f32)],
) -> Result<i64, Lfm3AudioError> {
    match val.dtype() {
        ValueType::Tensor {
            ty: TensorElementType::Float32,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f32>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            let width = *shape.last().unwrap_or(&0).max(&0) as usize;
            if width == 0 || data.len() < width {
                return Err(Lfm3AudioError::Onnx("empty tensor output".to_string()));
            }
            let row = &data[data.len() - width..];
            Ok(argmax_f32_with_bias(row, suppress, bonuses))
        }
        ValueType::Tensor {
            ty: TensorElementType::Float16,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f16>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            let width = *shape.last().unwrap_or(&0).max(&0) as usize;
            if width == 0 || data.len() < width {
                return Err(Lfm3AudioError::Onnx("empty f16 tensor output".to_string()));
            }
            let row = &data[data.len() - width..];
            Ok(argmax_f16_with_bias(row, suppress, bonuses))
        }
        other => Err(Lfm3AudioError::Onnx(format!(
            "unexpected logits tensor dtype: {other:?}"
        ))),
    }
}

fn argmax_f32_with_bias(row: &[f32], suppress: &[i64], bonuses: &[(usize, f32)]) -> i64 {
    let mut best_idx = 0usize;
    let mut best_val = f32::NEG_INFINITY;
    for (idx, &val) in row.iter().enumerate() {
        if val > best_val && !suppress.contains(&(idx as i64)) {
            best_val = val;
            best_idx = idx;
        }
    }
    // Only touch the tiny active trie candidate set (typically 0–20 token IDs) — O(1) overhead.
    for &(idx, boost) in bonuses {
        if let Some(&base) = row.get(idx) {
            let boosted = base + boost;
            if boosted > best_val && !suppress.contains(&(idx as i64)) {
                best_val = boosted;
                best_idx = idx;
            }
        }
    }
    best_idx as i64
}

fn argmax_f16_with_bias(row: &[f16], suppress: &[i64], bonuses: &[(usize, f32)]) -> i64 {
    let mut best_idx = 0usize;
    let mut best_val = f32::NEG_INFINITY;
    for (idx, &raw) in row.iter().enumerate() {
        let val = raw.to_f32();
        if val > best_val && !suppress.contains(&(idx as i64)) {
            best_val = val;
            best_idx = idx;
        }
    }
    for &(idx, boost) in bonuses {
        if let Some(&raw) = row.get(idx) {
            let boosted = raw.to_f32() + boost;
            if boosted > best_val && !suppress.contains(&(idx as i64)) {
                best_val = boosted;
                best_idx = idx;
            }
        }
    }
    best_idx as i64
}

fn extract_last_row_as_f32(val: &DynValue) -> Result<Vec<f32>, Lfm3AudioError> {
    match val.dtype() {
        ValueType::Tensor {
            ty: TensorElementType::Float32,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f32>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            let width = *shape.last().unwrap_or(&0).max(&0) as usize;
            if width == 0 || data.len() < width {
                return Err(Lfm3AudioError::Onnx("empty tensor output".to_string()));
            }
            Ok(data[data.len() - width..].to_vec())
        }
        ValueType::Tensor {
            ty: TensorElementType::Float16,
            ..
        } => {
            let (shape, data) = val
                .try_extract_tensor::<f16>()
                .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
            let width = *shape.last().unwrap_or(&0).max(&0) as usize;
            if width == 0 || data.len() < width {
                return Err(Lfm3AudioError::Onnx("empty f16 tensor output".to_string()));
            }
            Ok(data[data.len() - width..].iter().map(|v| v.to_f32()).collect())
        }
        other => Err(Lfm3AudioError::Onnx(format!(
            "unexpected tensor dtype: {other:?}"
        ))),
    }
}

fn sample_audio_frame(
    depth_decoder: &mut Session,
    hidden: &[f32],
    history: &VecDeque<[i64; NUM_CODEBOOKS]>,
    rng_state: &mut u64,
) -> Result<[i64; NUM_CODEBOOKS], Lfm3AudioError> {
    let mut order: [usize; NUM_CODEBOOKS] = core::array::from_fn(|i| i);
    for i in (1..NUM_CODEBOOKS).rev() {
        let j = (xorshift64(rng_state) as usize) % (i + 1);
        order.swap(i, j);
    }

    let mut codes = [0_i64; NUM_CODEBOOKS];
    let mut revealed = [false; NUM_CODEBOOKS];
    let mut cursor = 0usize;

    for group_len in MASKGIT_SCHEDULE {
        let pick = &order[cursor..cursor + group_len];
        cursor += group_len;

        let masked: Vec<bool> = revealed.iter().map(|r| !r).collect();
        let h_val = Tensor::from_array(([1usize, hidden.len()], hidden.to_vec()))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
        let c_val = Tensor::from_array(([1usize, NUM_CODEBOOKS], codes.to_vec()))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
        let m_val = Tensor::from_array(([1usize, NUM_CODEBOOKS], masked))
            .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;

        let outputs = depth_decoder
            .run(vec![
                (Cow::Borrowed("hidden_states"), SessionInputValue::from(h_val)),
                (Cow::Borrowed("codes"), SessionInputValue::from(c_val)),
                (Cow::Borrowed("masked"), SessionInputValue::from(m_val)),
            ])
            .map_err(|e| Lfm3AudioError::Onnx(format!("depth_decoder: {e}")))?;

        let logits_val = outputs
            .get("logits")
            .ok_or_else(|| Lfm3AudioError::Onnx("depth_decoder missing logits".to_string()))?;
        let (_, slice) = logits_val
            .try_extract_tensor::<f32>()
            .map_err(|e| Lfm3AudioError::Onnx(format!("depth logits extract: {e}")))?;
        if slice.len() < NUM_CODEBOOKS * CODEBOOK_SIZE {
            return Err(Lfm3AudioError::Onnx("depth_decoder logits size mismatch".to_string()));
        }

        for &k in pick {
            let offset = k * CODEBOOK_SIZE;
            let mut row = slice[offset..offset + CODEBOOK_SIZE].to_vec();
            // Audio repetition penalty = 1.1 across recent frames for codebook k
            for past_frame in history {
                if let Ok(idx) = usize::try_from(past_frame[k]) {
                    if let Some(v) = row.get_mut(idx) {
                        if *v < 0.0 {
                            *v *= 1.1;
                        } else {
                            *v /= 1.1;
                        }
                    }
                }
            }
            codes[k] = sample_top_k(&row, 128, 1.0, rng_state);
            revealed[k] = true;
        }
    }

    if codes.iter().any(|&c| c == AUDIO_EOS_CODE) {
        codes.fill(AUDIO_EOS_CODE);
    }
    Ok(codes)
}

fn sample_top_k(scores: &[f32], top_k: usize, temperature: f32, rng_state: &mut u64) -> i64 {
    let k = top_k.min(scores.len()).max(1);
    let inv_temp = 1.0 / (temperature.max(1e-4) as f64);
    let mut indexed: Vec<(usize, f64)> = scores
        .iter()
        .enumerate()
        .map(|(i, &s)| (i, (s as f64) * inv_temp))
        .collect();
    // O(N) partial selection instead of full O(N log N) sort over all 2,049 codebook entries.
    if k < indexed.len() {
        indexed.select_nth_unstable_by(k - 1, |a, b| b.1.total_cmp(&a.1));
        indexed.truncate(k);
    }

    let max_logit = indexed
        .iter()
        .map(|(_, v)| *v)
        .fold(f64::NEG_INFINITY, f64::max);
    let mut probs = Vec::with_capacity(k);
    let mut sum = 0.0_f64;
    for (_, val) in &indexed {
        let p = (*val - max_logit).exp();
        probs.push(p);
        sum += p;
    }
    if sum <= 0.0 || !sum.is_finite() {
        return indexed
            .iter()
            .max_by(|a, b| a.1.total_cmp(&b.1))
            .map(|x| x.0 as i64)
            .unwrap_or(0);
    }
    let u = (xorshift64(rng_state) as f64 / u64::MAX as f64) * sum;
    let mut acc = 0.0_f64;
    for (i, p) in probs.iter().enumerate() {
        acc += *p;
        if u <= acc {
            return indexed[i].0 as i64;
        }
    }
    indexed.last().map(|x| x.0 as i64).unwrap_or(0)
}

fn decode_codec_frames(
    model: &mut LoadedModel,
    frames: &[[i64; NUM_CODEBOOKS]],
) -> Result<Vec<f32>, Lfm3AudioError> {
    let valid_frames: Vec<&[i64; NUM_CODEBOOKS]> = frames
        .iter()
        .filter(|f| f.iter().all(|&c| (0..AUDIO_EOS_CODE).contains(&c)))
        .collect();
    let f_count = valid_frames.len();
    if f_count == 0 {
        return Ok(Vec::new());
    }
    ensure_codec_decoder(model)?;
    // Transpose [F, 12] -> [1, 12, F]
    let mut transposed = Vec::with_capacity(NUM_CODEBOOKS * f_count);
    for cb in 0..NUM_CODEBOOKS {
        for frame in &valid_frames {
            transposed.push(frame[cb]);
        }
    }
    let codes_val = Tensor::from_array(([1usize, NUM_CODEBOOKS, f_count], transposed))
        .map_err(|e| Lfm3AudioError::Onnx(e.to_string()))?;
    let codec_decoder = model
        .codec_decoder
        .as_mut()
        .expect("codec_decoder initialized");
    let outputs = codec_decoder
        .run(vec![(Cow::Borrowed("audio_codes"), SessionInputValue::from(codes_val))])
        .map_err(|e| Lfm3AudioError::Onnx(format!("codec_decoder: {e}")))?;
    let feat_val = outputs
        .get("stft_features")
        .ok_or_else(|| Lfm3AudioError::Onnx("codec_decoder missing stft_features".to_string()))?;
    let (shape, data) = feat_val
        .try_extract_tensor::<f32>()
        .map_err(|e| Lfm3AudioError::Onnx(format!("stft_features extract: {e}")))?;

    let cols = *shape.last().unwrap_or(&0).max(&0) as usize;
    let rows = if cols > 0 { data.len() / cols } else { 0 };
    if cols != CODEC_N_FFT + 2 || rows == 0 {
        return Err(Lfm3AudioError::Onnx(format!(
            "unexpected stft_features shape {:?} (expected [1, T, {}])",
            shape,
            CODEC_N_FFT + 2
        )));
    }
    Ok(istft_same_padding(data, rows, CODEC_N_FFT, CODEC_HOP_LEN))
}

// MARK: - Signal Processing (Slaney Log-Mel & LiquidCodec iSTFT)

fn hz_to_mel_slaney(freq: f64) -> f64 {
    const MIN_LOG_HZ: f64 = 1000.0;
    const MIN_LOG_MEL: f64 = 15.0;
    let logstep = 6.4_f64.ln() / 27.0;
    if freq >= MIN_LOG_HZ {
        MIN_LOG_MEL + (freq / MIN_LOG_HZ).ln() / logstep
    } else {
        3.0 * freq / 200.0
    }
}

fn mel_to_hz_slaney(mel: f64) -> f64 {
    const MIN_LOG_MEL: f64 = 15.0;
    let logstep = 6.4_f64.ln() / 27.0;
    if mel >= MIN_LOG_MEL {
        1000.0 * (logstep * (mel - MIN_LOG_MEL)).exp()
    } else {
        200.0 * mel / 3.0
    }
}

/// Returns Slaney mel filterbank [num_mels, n_fft/2 + 1] matching transformers.audio_utils.mel_filter_bank.
pub fn build_slaney_mel_filters(n_fft: usize, num_mels: usize, sample_rate: f64) -> Vec<f64> {
    let n_bins = n_fft / 2 + 1;
    let min_mel = hz_to_mel_slaney(0.0);
    let max_mel = hz_to_mel_slaney(sample_rate / 2.0);

    let mel_edges: Vec<f64> = (0..(num_mels + 2))
        .map(|i| {
            let frac = i as f64 / (num_mels + 1) as f64;
            mel_to_hz_slaney(min_mel + frac * (max_mel - min_mel))
        })
        .collect();

    let fft_freqs: Vec<f64> = (0..n_bins)
        .map(|k| (k as f64) * (sample_rate / 2.0) / ((n_bins - 1) as f64))
        .collect();

    let mut filters = vec![0.0_f64; num_mels * n_bins];
    for m in 0..num_mels {
        let f_left = mel_edges[m];
        let f_center = mel_edges[m + 1];
        let f_right = mel_edges[m + 2];
        let enorm = if f_right > f_left {
            2.0 / (f_right - f_left)
        } else {
            0.0
        };
        let d_left = (f_center - f_left).max(1e-12);
        let d_right = (f_right - f_center).max(1e-12);
        for k in 0..n_bins {
            let f = fft_freqs[k];
            let lower = (f - f_left) / d_left;
            let upper = (f_right - f) / d_right;
            let val = lower.min(upper).max(0.0) * enorm;
            filters[m * n_bins + k] = val;
        }
    }
    filters
}

fn build_sparse_mel_filters(
    dense: &[f64],
    num_mels: usize,
    n_bins: usize,
) -> Vec<SparseMelFilter> {
    let mut out = Vec::with_capacity(num_mels);
    for m in 0..num_mels {
        let row = &dense[m * n_bins..(m + 1) * n_bins];
        let first = row.iter().position(|&v| v > 0.0);
        let last = row.iter().rposition(|&v| v > 0.0);
        if let (Some(start), Some(end)) = (first, last) {
            out.push(SparseMelFilter {
                start_bin: start,
                weights: row[start..=end].to_vec(),
            });
        } else {
            out.push(SparseMelFilter {
                start_bin: 0,
                weights: Vec::new(),
            });
        }
    }
    out
}

fn cached_mel_fft_and_window() -> (&'static Arc<dyn RealToComplex<f64>>, &'static [f64]) {
    static MEL_RESOURCES: OnceLock<(Arc<dyn RealToComplex<f64>>, Vec<f64>)> = OnceLock::new();
    let (plan, win) = MEL_RESOURCES.get_or_init(|| {
        let mut planner = RealFftPlanner::<f64>::new();
        let plan = planner.plan_fft_forward(MEL_N_FFT);
        let window: Vec<f64> = (0..MEL_WIN_LEN)
            .map(|i| 0.5 - 0.5 * (2.0 * PI * (i as f64) / (MEL_WIN_LEN as f64)).cos())
            .collect();
        (plan, window)
    });
    (plan, win.as_slice())
}

fn cached_codec_ifft_and_window() -> (&'static Arc<dyn ComplexToReal<f64>>, &'static [f64]) {
    static CODEC_RESOURCES: OnceLock<(Arc<dyn ComplexToReal<f64>>, Vec<f64>)> = OnceLock::new();
    let (plan, win) = CODEC_RESOURCES.get_or_init(|| {
        let mut planner = RealFftPlanner::<f64>::new();
        let plan = planner.plan_fft_inverse(CODEC_N_FFT);
        let window: Vec<f64> = (0..CODEC_N_FFT)
            .map(|i| 0.5 - 0.5 * (2.0 * PI * (i as f64) / (CODEC_N_FFT as f64)).cos())
            .collect();
        (plan, window)
    });
    (plan, win.as_slice())
}

fn compute_log_mel_sparse(samples: &[f32], sparse_filters: &[SparseMelFilter]) -> (Vec<f32>, usize) {
    let n = samples.len();
    let padded_len = if n < MEL_N_FFT {
        MEL_N_FFT
    } else {
        let rem = (n - MEL_N_FFT) % MEL_HOP_LEN;
        if rem == 0 {
            n
        } else {
            n + (MEL_HOP_LEN - rem)
        }
    };
    let num_frames = 1 + (padded_len - MEL_N_FFT) / MEL_HOP_LEN;

    let mut padded = vec![0.0_f64; padded_len];
    for (i, &s) in samples.iter().enumerate() {
        padded[i] = s as f64;
    }

    let (r2c, window) = cached_mel_fft_and_window();
    let n_bins = MEL_N_FFT / 2 + 1;
    let mut in_buf = vec![0.0_f64; MEL_N_FFT];
    let mut out_buf = r2c.make_output_vec();
    let mut power = vec![0.0_f64; n_bins];
    let mut features = vec![0.0_f32; MEL_BINS * num_frames];

    for t in 0..num_frames {
        let start = t * MEL_HOP_LEN;
        for i in 0..MEL_N_FFT {
            in_buf[i] = padded[start + i] * window[i];
        }
        let _ = r2c.process(&mut in_buf, &mut out_buf);
        for k in 0..n_bins {
            let c = out_buf[k];
            power[k] = c.re * c.re + c.im * c.im;
        }
        for (m, filter) in sparse_filters.iter().enumerate() {
            let mut sum = 0.0_f64;
            let p_slice = &power[filter.start_bin..filter.start_bin + filter.weights.len()];
            for (&w, &p) in filter.weights.iter().zip(p_slice.iter()) {
                sum += w * p;
            }
            let log_val = if sum > 0.0 {
                sum.log10().max(MEL_LOG_FLOOR)
            } else {
                MEL_LOG_FLOOR
            };
            features[m * num_frames + t] = ((log_val + MEL_OFFSET) / MEL_DIVISOR) as f32;
        }
    }

    (features, num_frames)
}

/// Computes normalized log-mel spectrogram [128 * num_frames] row-major as float32.
pub fn compute_log_mel(samples: &[f32], mel_filters: &[f64]) -> (Vec<f32>, usize) {
    let sparse = build_sparse_mel_filters(mel_filters, MEL_BINS, MEL_N_FFT / 2 + 1);
    compute_log_mel_sparse(samples, &sparse)
}

/// Exact LiquidCodec iSTFT reconstruction from [rows, n_fft + 2] stft_features to 24 kHz waveform.
pub fn istft_same_padding(
    stft_features: &[f32],
    rows: usize,
    n_fft: usize,
    hop_length: usize,
) -> Vec<f32> {
    if rows == 0 {
        return Vec::new();
    }
    let bins = n_fft / 2 + 1;
    let stride = n_fft + 2;
    let size = (rows - 1) * hop_length + n_fft;

    let (c2r, window_owned): (Arc<dyn ComplexToReal<f64>>, Cow<'static, [f64]>) = if n_fft == CODEC_N_FFT {
        let (cached_plan, cached_win) = cached_codec_ifft_and_window();
        (Arc::clone(cached_plan), Cow::Borrowed(cached_win))
    } else {
        let mut planner = RealFftPlanner::<f64>::new();
        let plan = planner.plan_fft_inverse(n_fft);
        let win: Vec<f64> = (0..n_fft)
            .map(|i| 0.5 - 0.5 * (2.0 * PI * (i as f64) / (n_fft as f64)).cos())
            .collect();
        (plan, Cow::Owned(win))
    };
    let window = window_owned.as_ref();
    let mut spec_buf = vec![Complex::new(0.0, 0.0); bins];
    let mut time_buf = vec![0.0_f64; n_fft];
    let inv_scale = 1.0 / (n_fft as f64);

    let mut wave = vec![0.0_f64; size];
    let mut envelope = vec![0.0_f64; size];

    for t in 0..rows {
        let row = &stft_features[t * stride..(t + 1) * stride];
        for k in 0..bins {
            let mag = (row[k] as f64).clamp(-20.0, 20.0).exp();
            let phase = row[bins + k] as f64;
            spec_buf[k] = Complex::new(mag * phase.cos(), mag * phase.sin());
        }
        // realfft requires DC & Nyquist imaginary parts to be zero
        spec_buf[0].im = 0.0;
        spec_buf[bins - 1].im = 0.0;
        let _ = c2r.process(&mut spec_buf, &mut time_buf);

        let base = t * hop_length;
        for i in 0..n_fft {
            let sample = time_buf[i] * inv_scale * window[i];
            wave[base + i] += sample;
            envelope[base + i] += window[i] * window[i];
        }
    }

    let pad = (n_fft - hop_length) / 2;
    if size <= pad * 2 {
        return Vec::new();
    }
    let trimmed_len = size - pad * 2;
    let mut out = Vec::with_capacity(trimmed_len);
    for idx in pad..(size - pad) {
        let env = envelope[idx];
        let v = if env > 1e-11 { wave[idx] / env } else { 0.0 };
        out.push((v as f32).clamp(-1.0, 1.0));
    }
    out
}

pub fn parse_wav_to_16k_mono(wav_bytes: &[u8]) -> Result<Vec<f32>, Lfm3AudioError> {
    if wav_bytes.len() < 44 || &wav_bytes[0..4] != b"RIFF" || &wav_bytes[8..12] != b"WAVE" {
        return Err(Lfm3AudioError::InvalidAudio(
            "expected RIFF/WAVE audio payload".to_string(),
        ));
    }

    let mut pos = 12usize;
    let mut audio_format: u16 = 1;
    let mut channels: u16 = 1;
    let mut sample_rate: u32 = 16_000;
    let mut bits_per_sample: u16 = 16;
    let mut data_chunk: Option<&[u8]> = None;

    while pos + 8 <= wav_bytes.len() {
        let id = &wav_bytes[pos..pos + 4];
        let size = u32::from_le_bytes(wav_bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
        pos += 8;
        let avail = wav_bytes.len().saturating_sub(pos);
        let chunk_end = pos + size.min(avail);

        if id == b"fmt " && chunk_end - pos >= 16 {
            audio_format = u16::from_le_bytes([wav_bytes[pos], wav_bytes[pos + 1]]);
            channels = u16::from_le_bytes([wav_bytes[pos + 2], wav_bytes[pos + 3]]).max(1);
            sample_rate = u32::from_le_bytes(wav_bytes[pos + 4..pos + 8].try_into().unwrap());
            bits_per_sample = u16::from_le_bytes([wav_bytes[pos + 14], wav_bytes[pos + 15]]);
        } else if id == b"data" {
            data_chunk = Some(&wav_bytes[pos..chunk_end]);
            break;
        }
        pos = chunk_end + (size & 1);
    }

    let pcm = data_chunk.ok_or_else(|| Lfm3AudioError::InvalidAudio("missing WAV data chunk".to_string()))?;
    let bytes_per_sample = (bits_per_sample / 8) as usize;
    if bytes_per_sample == 0 {
        return Err(Lfm3AudioError::InvalidAudio("invalid WAV bit depth".to_string()));
    }
    let frame_bytes = bytes_per_sample * channels as usize;
    let frame_count = pcm.len() / frame_bytes.max(1);
    let mut mono = Vec::with_capacity(frame_count);

    let ch_count = channels as usize;
    let inv_ch = 1.0 / (channels as f32);
    match (audio_format, bits_per_sample) {
        (1, 16) => {
            if ch_count == 1 {
                for chunk in pcm[..frame_count * 2].chunks_exact(2) {
                    mono.push(i16::from_le_bytes([chunk[0], chunk[1]]) as f32 * (1.0 / 32768.0));
                }
            } else {
                for frame in pcm[..frame_count * frame_bytes].chunks_exact(frame_bytes) {
                    let mut acc = 0.0_f32;
                    for sample in frame.chunks_exact(2) {
                        acc += i16::from_le_bytes([sample[0], sample[1]]) as f32 * (1.0 / 32768.0);
                    }
                    mono.push(acc * inv_ch);
                }
            }
        }
        (1, 32) => {
            for frame in pcm[..frame_count * frame_bytes].chunks_exact(frame_bytes) {
                let mut acc = 0.0_f32;
                for sample in frame.chunks_exact(4) {
                    acc += i32::from_le_bytes([sample[0], sample[1], sample[2], sample[3]]) as f32
                        * (1.0 / 2_147_483_648.0);
                }
                mono.push(acc * inv_ch);
            }
        }
        (3, 32) => {
            for frame in pcm[..frame_count * frame_bytes].chunks_exact(frame_bytes) {
                let mut acc = 0.0_f32;
                for sample in frame.chunks_exact(4) {
                    acc += f32::from_le_bytes([sample[0], sample[1], sample[2], sample[3]]);
                }
                mono.push(acc * inv_ch);
            }
        }
        _ => {
            return Err(Lfm3AudioError::InvalidAudio(format!(
                "unsupported WAV format {audio_format} / {bits_per_sample}-bit"
            )));
        }
    }

    if sample_rate == MEL_SAMPLE_RATE || mono.is_empty() {
        return Ok(mono);
    }

    let ratio = sample_rate as f64 / MEL_SAMPLE_RATE as f64;
    let out_len = ((mono.len() as f64) / ratio).round().max(1.0) as usize;
    let mut resampled = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let src_pos = (i as f64) * ratio;
        let lo = (src_pos.floor() as usize).min(mono.len() - 1);
        let hi = (lo + 1).min(mono.len() - 1);
        let frac = (src_pos - lo as f64) as f32;
        resampled.push(mono[lo] * (1.0 - frac) + mono[hi] * frac);
    }
    Ok(resampled)
}

pub fn encode_pcm_to_wav_24k(samples: &[f32]) -> Vec<u8> {
    let data_bytes = (samples.len() * 2) as u32;
    let riff_size = 36 + data_bytes;
    let mut out = Vec::with_capacity(44 + data_bytes as usize);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16_u32.to_le_bytes());
    out.extend_from_slice(&1_u16.to_le_bytes()); // PCM
    out.extend_from_slice(&1_u16.to_le_bytes()); // mono
    out.extend_from_slice(&CODEC_SAMPLE_RATE.to_le_bytes());
    out.extend_from_slice(&(CODEC_SAMPLE_RATE * 2).to_le_bytes());
    out.extend_from_slice(&2_u16.to_le_bytes());
    out.extend_from_slice(&16_u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_bytes.to_le_bytes());
    for &s in samples {
        let clamped = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
        out.extend_from_slice(&clamped.to_le_bytes());
    }
    out
}

// MARK: - Formatting & Prompt Helpers

pub fn format_chat_prompt(
    system: &str,
    user: Option<&str>,
    tools: &[Value],
    assistant_prefill: Option<&str>,
) -> String {
    let (prefix, suffix) = format_chat_prompt_parts(system, user, tools, assistant_prefill);
    let mut out = String::with_capacity(prefix.len() + suffix.len());
    out.push_str(&prefix);
    out.push_str(&suffix);
    out
}

/// Splits a chat prompt into its cacheable static `(system + tools)` prefix and dynamic
/// `(user + assistant prefill)` suffix so `PrefixStateCache` can skip re-prefilling the system block.
pub fn format_chat_prompt_parts(
    system: &str,
    user: Option<&str>,
    tools: &[Value],
    assistant_prefill: Option<&str>,
) -> (String, String) {
    let mut prefix = String::from("<|startoftext|>");

    let mut sys_block = system.trim().to_string();
    if !tools.is_empty() {
        let tool_lines: Vec<String> = tools
            .iter()
            .filter_map(|t| {
                let fn_val = t.get("function").unwrap_or(t);
                serde_json::to_string(fn_val).ok()
            })
            .collect();
        if !tool_lines.is_empty() {
            if !sys_block.is_empty() {
                sys_block.push_str("\n\n");
            }
            sys_block.push_str("<tools>\n");
            sys_block.push_str(&tool_lines.join("\n"));
            sys_block.push_str("\n</tools>");
        }
    }

    if !sys_block.is_empty() {
        prefix.push_str("<|im_start|>system\n");
        prefix.push_str(&sys_block);
        prefix.push_str("<|im_end|>\n");
    }

    let mut suffix = String::new();
    if let Some(u) = user {
        suffix.push_str("<|im_start|>user\n");
        suffix.push_str(u);
        suffix.push_str("<|im_end|>\n");
    }

    suffix.push_str("<|im_start|>assistant\n");
    if let Some(prefill) = assistant_prefill {
        suffix.push_str(prefill);
    }
    (prefix, suffix)
}

fn build_dictation_static_system_prompt(style: &str, language: Option<&str>) -> String {
    if style == "raw" {
        if let Some(lang) = language
            .map(str::trim)
            .filter(|s| !s.is_empty() && *s != "auto" && *s != "multi")
        {
            return format!("Perform ASR in {}.", normalize_language_name(lang));
        }
        return "Perform ASR.".to_string();
    }

    let style_rule = match style {
        "professional" => "Write crisp, polished, professional prose with clean punctuation and capitalization.",
        "concise" => "Remove fillers (um, uh, like, you know) and tighten phrasing while preserving all meaning.",
        "expanded" => "Write clear, complete, well-structured sentences preserving the speaker's exact intent.",
        _ => "Fix punctuation, capitalization, spelling, stutters, and spoken self-corrections while staying faithful to the speaker's exact words.",
    };

    format!(
        "Listen carefully to the dictation audio and output ONLY the final cleaned text (never answer questions inside it and never add quotes or explanations). If the speaker corrects or restarts themselves mid-dictation (e.g. 'wait', 'no wait', 'oops', 'I mean', 'actually', 'scratch that'), discard the mistaken phrase and keep ONLY the corrected version. {style_rule}"
    )
}

fn build_dictation_user_turn(audio_tag: &str, vocabulary: &[String], app_context: &str) -> String {
    let mut parts: Vec<String> = Vec::new();
    let app = app_context.trim();
    if !app.is_empty() {
        parts.push(format!("[App: {app}]"));
    }
    if !vocabulary.is_empty() {
        let terms: Vec<&str> = vocabulary
            .iter()
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .take(40)
            .collect();
        if !terms.is_empty() {
            parts.push(format!("[Spellings: {}]", terms.join(", ")));
        }
    }
    parts.push(audio_tag.to_string());
    parts.join("\n")
}

fn sanitize_model_text(raw: &str) -> String {
    let mut text = raw.trim().to_string();
    if let Some(start) = text.find("<think>") {
        if let Some(rel_end) = text[start..].find("</think>") {
            let mut stripped = String::with_capacity(text.len());
            stripped.push_str(&text[..start]);
            stripped.push_str(&text[start + rel_end + "</think>".len()..]);
            text = stripped.trim().to_string();
        } else {
            text = text[..start].trim().to_string();
        }
    } else if let Some(rel_end) = text.find("</think>") {
        text = text[rel_end + "</think>".len()..].trim().to_string();
    }
    if text.len() >= 2 && text.starts_with('"') && text.ends_with('"') {
        let inner = text[1..text.len() - 1].trim();
        if !inner.contains('"') {
            return inner.to_string();
        }
    }
    text
}

fn normalize_language_name(raw: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "en" | "en-us" | "en-gb" | "english" => "English".to_string(),
        "es" | "es-es" | "es-mx" | "spanish" | "español" => "Spanish".to_string(),
        "fr" | "french" => "French".to_string(),
        "de" | "german" => "German".to_string(),
        "pt" | "portuguese" => "Portuguese".to_string(),
        "it" | "italian" => "Italian".to_string(),
        "ja" | "japanese" => "Japanese".to_string(),
        "ko" | "korean" => "Korean".to_string(),
        "zh" | "chinese" => "Chinese".to_string(),
        "ar" | "arabic" => "Arabic".to_string(),
        other => {
            if other.is_empty() {
                "English".to_string()
            } else {
                raw.trim().to_string()
            }
        }
    }
}

fn normalize_tts_language_name(raw: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "en" | "en-us" | "english" | "" => "American English".to_string(),
        "en-gb" => "British English".to_string(),
        other => normalize_language_name(other),
    }
}

fn normalize_voice(raw: &str) -> &'static str {
    if raw.trim().eq_ignore_ascii_case("male") {
        "male"
    } else {
        "female"
    }
}

fn xorshift64(state: &mut u64) -> u64 {
    let mut x = *state;
    if x == 0 {
        x = 0x5EED_CAFE_BABE_1234;
    }
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    *state = x;
    x
}

fn loaded_seed_mix(ids: &[i64]) -> u64 {
    let mut acc = 0x1234_5678_9ABC_DEF0_u64;
    for &id in ids.iter().take(64) {
        acc = acc.rotate_left(7) ^ (id as u64);
    }
    acc
}

pub fn base64_encode(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = Vec::with_capacity(bytes.len().div_ceil(3) * 4);
    let mut chunks = bytes.chunks_exact(3);
    for chunk in &mut chunks {
        let triple = ((chunk[0] as u32) << 16) | ((chunk[1] as u32) << 8) | (chunk[2] as u32);
        out.push(ALPHABET[((triple >> 18) & 0x3F) as usize]);
        out.push(ALPHABET[((triple >> 12) & 0x3F) as usize]);
        out.push(ALPHABET[((triple >> 6) & 0x3F) as usize]);
        out.push(ALPHABET[(triple & 0x3F) as usize]);
    }
    let rem = chunks.remainder();
    if !rem.is_empty() {
        let b0 = rem[0] as u32;
        let b1 = if rem.len() > 1 { rem[1] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8);
        out.push(ALPHABET[((triple >> 18) & 0x3F) as usize]);
        out.push(ALPHABET[((triple >> 12) & 0x3F) as usize]);
        out.push(if rem.len() > 1 {
            ALPHABET[((triple >> 6) & 0x3F) as usize]
        } else {
            b'='
        });
        out.push(b'=');
    }
    // Safety: ALPHABET and '=' are strictly valid ASCII / UTF-8.
    unsafe { String::from_utf8_unchecked(out) }
}

pub fn base64_decode(input: &str) -> Result<Vec<u8>, Lfm3AudioError> {
    const INVALID: u8 = 0xFF;
    const PAD: u8 = 0xFE;
    const LUT: [u8; 256] = {
        let mut table = [INVALID; 256];
        let mut c = b'A';
        while c <= b'Z' {
            table[c as usize] = c - b'A';
            c += 1;
        }
        let mut c = b'a';
        while c <= b'z' {
            table[c as usize] = c - b'a' + 26;
            c += 1;
        }
        let mut c = b'0';
        while c <= b'9' {
            table[c as usize] = c - b'0' + 52;
            c += 1;
        }
        table[b'+' as usize] = 62;
        table[b'/' as usize] = 63;
        table[b'=' as usize] = PAD;
        table
    };

    let mut out = Vec::with_capacity((input.len() / 4) * 3);
    let mut quad = [0u8; 4];
    let mut qlen = 0usize;

    for b in input.bytes() {
        if b.is_ascii_whitespace() {
            continue;
        }
        quad[qlen] = b;
        qlen += 1;
        if qlen == 4 {
            qlen = 0;
            let v0 = LUT[quad[0] as usize];
            let v1 = LUT[quad[1] as usize];
            let v2 = LUT[quad[2] as usize];
            let v3 = LUT[quad[3] as usize];
            if v0 >= 64 || v1 >= 64 || v2 == INVALID || v3 == INVALID {
                return Err(Lfm3AudioError::InvalidArgument(
                    "invalid base64 character".to_string(),
                ));
            }
            let pad2 = v2 == PAD;
            let pad3 = v3 == PAD;
            if pad2 && !pad3 {
                return Err(Lfm3AudioError::InvalidArgument(
                    "invalid base64 padding".to_string(),
                ));
            }
            let b2 = if pad2 { 0 } else { v2 };
            let b3 = if pad3 { 0 } else { v3 };
            out.push((v0 << 2) | (v1 >> 4));
            if !pad2 {
                out.push((v1 << 4) | (b2 >> 2));
                if !pad3 {
                    out.push((b2 << 6) | b3);
                }
            }
        }
    }
    if qlen != 0 {
        return Err(Lfm3AudioError::InvalidArgument(
            "invalid base64 length".to_string(),
        ));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slaney_mel_filters_have_expected_shape_and_unit_peaks() {
        let filters = build_slaney_mel_filters(400, 128, 16_000.0);
        assert_eq!(filters.len(), 128 * 201);
        assert!(filters.iter().all(|v| v.is_finite() && *v >= 0.0));
        // Every filter triangle must have positive weight
        for m in 0..128 {
            let sum: f64 = filters[m * 201..(m + 1) * 201].iter().sum();
            assert!(sum > 0.0, "empty mel filter at index {m}");
        }
    }

    #[test]
    fn compute_log_mel_matches_expected_frame_and_token_counts() {
        let filters = build_slaney_mel_filters(400, 128, 16_000.0);
        // 1.0 second = 16000 samples -> 1 + (16000 - 400)/160 = 98.5 -> padded 16080 -> 99 frames
        let silence = vec![0.0_f32; 16_000];
        let (feats, frames) = compute_log_mel(&silence, &filters);
        assert_eq!(frames, 99);
        assert_eq!(feats.len(), 128 * 99);
        // log10(0) clamps at -12.0 -> (-12.0 + 4.0) / 4.0 = -2.0
        assert!((feats[0] + 2.0).abs() < 1e-5);
        assert_eq!(frames.div_ceil(8), 13);
    }

    #[test]
    fn wav_roundtrip_16k_and_24k_work() {
        let samples = vec![0.25_f32; 480];
        let wav = encode_pcm_to_wav_24k(&samples);
        let parsed = parse_wav_to_16k_mono(&wav).unwrap();
        // 480 samples at 24kHz -> 320 samples at 16kHz
        assert_eq!(parsed.len(), 320);
        assert!((parsed[100] - 0.25).abs() < 0.01);
    }

    #[test]
    fn istft_produces_expected_length_and_finite_wave() {
        let rows = 6;
        let stride = CODEC_N_FFT + 2;
        let features = vec![0.0_f32; rows * stride];
        let wave = istft_same_padding(&features, rows, CODEC_N_FFT, CODEC_HOP_LEN);
        assert_eq!(wave.len(), (rows - 1) * CODEC_HOP_LEN + CODEC_HOP_LEN);
        assert!(wave.iter().all(|x| x.is_finite()));
    }

    #[test]
    fn chat_prompt_includes_tools_and_prefill() {
        let tool = builtin_escalation_tool_json();
        let prompt = format_chat_prompt("Sys", Some("<|audio|>"), &[tool], Some("<think></think>"));
        assert!(prompt.starts_with("<|startoftext|><|im_start|>system\nSys\n\n<tools>"));
        assert!(prompt.contains("<|im_start|>user\n<|audio|><|im_end|>"));
        assert!(prompt.ends_with("<|im_start|>assistant\n<think></think>"));
    }

    #[test]
    fn vision_smart_resize_and_patchify_match_lfm3_omni_layout() {
        let img = image::RgbImage::from_pixel(640, 360, image::Rgb([128, 255, 0]));
        let mut png_bytes = Vec::new();
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut std::io::Cursor::new(&mut png_bytes), image::ImageFormat::Png)
            .unwrap();
        let (patches, gh_blocks, gw_blocks) = encode_image_bytes_to_lfm3_patches(&png_bytes).unwrap();
        // 640x360 -> nearest /32: 640x352 -> grid_h=22, grid_w=40 -> blocks=11x20=220 tokens
        assert_eq!(gh_blocks, 11);
        assert_eq!(gw_blocks, 20);
        assert_eq!(patches.len(), gh_blocks * gw_blocks * 4 * 1536);
        assert!(patches.iter().all(|v| (-1.01..=1.01).contains(v)));
    }

    #[test]
    fn zero_copy_argmax_applies_suppression_and_trie_boost() {
        let logits = [0.2_f32, 3.0, 2.1, 4.5, 1.0];
        // Token 3 is suppressed; token 1 has base 3.0; token 2 gets +2.6 trie boost -> 4.7 wins!
        let picked = argmax_f32_with_bias(&logits, &[3], &[(2, 2.6)]);
        assert_eq!(picked, 2);

        // Without boost, token 1 (3.0) wins while token 3 (4.5) stays suppressed.
        let picked_unboosted = argmax_f32_with_bias(&logits, &[3], &[]);
        assert_eq!(picked_unboosted, 1);
    }

    #[test]
    fn prefix_prompt_split_keeps_system_and_tools_in_cacheable_prefix() {
        let tool = builtin_escalation_tool_json();
        let (prefix, suffix) =
            format_chat_prompt_parts("Static sys", Some("<|audio|>"), &[tool], Some("<think></think>"));
        assert!(prefix.starts_with("<|startoftext|><|im_start|>system\nStatic sys"));
        assert!(prefix.contains("<tools>"));
        assert!(prefix.ends_with("<|im_end|>\n"));
        assert!(!prefix.contains("<|audio|>"));
        assert!(suffix.starts_with("<|im_start|>user\n<|audio|><|im_end|>\n<|im_start|>assistant\n<think></think>"));
    }

    #[test]
    fn trim_kv_heads_preserves_bos_sink_and_most_recent_tokens() {
        // 2 heads, 5 tokens, dim 2 -> trim to max 3 tokens => [tok0, tok3, tok4] per head
        let mut bits = Vec::new();
        for h in 0..2u16 {
            for t in 0..5u16 {
                bits.push(h * 100 + t * 10 + 1);
                bits.push(h * 100 + t * 10 + 2);
            }
        }
        let (new_len, trimmed) = trim_kv_heads_f16(&bits, 2, 5, 2, 3);
        assert_eq!(new_len, 3);
        assert_eq!(
            trimmed,
            vec![
                1, 2, 31, 32, 41, 42, // head 0: tok 0, 3, 4
                101, 102, 131, 132, 141, 142, // head 1: tok 0, 3, 4
            ]
        );
    }

    #[test]
    #[ignore = "requires local installed lfm3-omni-2b-onnx bundle"]
    fn live_global_kv_memory_persists_and_recalls_unseen_facts_across_restart() {
        let models = ModelManager::from_env();
        let (_, _, installed) = models.preferred_lfm3_bundle();
        assert!(installed, "local LFM3 ONNX bundle must be installed to run live test");

        let kv_path = std::env::temp_dir().join(format!("ember-kv-live-{}.bin", uuid::Uuid::new_v4()));

        // Session 1: Remember 3 strictly unseen facts in LFM3's 6 global KV layers and save to disk!
        {
            let rt1 = Lfm3AudioRuntime::with_kv_memory_path(kv_path.clone());
            let st1 = rt1
                .remember_kv_memory(&models, "Project Zylar is hosted in Prague.")
                .expect("remember fact 1");
            let st2 = rt1
                .remember_kv_memory(&models, "Project Tavor stores data in ScyllaDB.")
                .expect("remember fact 2");
            let st3 = rt1
                .remember_kv_memory(&models, "Project Brevik is written in Zig.")
                .expect("remember fact 3");
            eprintln!(
                "[Session 1] KV bank: {} tokens, {:.1} KB across {} global layers (entries: {}, {}, {})",
                st3.tokens,
                st3.bytes as f64 / 1024.0,
                st3.layers,
                st1.entries,
                st2.entries,
                st3.entries
            );
            assert!(st3.tokens > 20);
            assert_eq!(st3.layers, 6);
            assert!(kv_path.is_file());
        } // rt1 dropped — simulates full engine restart!

        // Session 2: Brand-new runtime loads ember_kv_memory.bin from disk and answers with ZERO prompt memory_context!
        let rt2 = Lfm3AudioRuntime::with_kv_memory_path(kv_path.clone());
        let loaded_status = rt2.kv_memory_status();
        assert!(loaded_status.tokens > 20);
        assert_eq!(loaded_status.layers, 6);

        let a1 = rt2
            .route_and_answer(
                &models,
                None,
                None,
                Some("Which city is Project Zylar hosted in? Reply with just the city name."),
                None, // ZERO text memory_context! 100% in-transformer Global-KV recall!
                &[],
                &[],
                false,
                "female",
                false,
            )
            .expect("query 1");
        let a2 = rt2
            .route_and_answer(
                &models,
                None,
                None,
                Some("What database does Project Tavor store data in? Reply with just the database name."),
                None,
                &[],
                &[],
                false,
                "female",
                false,
            )
            .expect("query 2");
        let a3 = rt2
            .route_and_answer(
                &models,
                None,
                None,
                Some("What programming language is Project Brevik written in? Reply with just the language."),
                None,
                &[],
                &[],
                false,
                "female",
                false,
            )
            .expect("query 3");

        eprintln!("[Session 2 — ZERO prompt context, AFTER restart!]");
        eprintln!("  Q1 (Zylar city):  {:?} ({} ms)", a1.text, a1.latency_ms);
        eprintln!("  Q2 (Tavor db):    {:?} ({} ms)", a2.text, a2.latency_ms);
        eprintln!("  Q3 (Brevik lang): {:?} ({} ms)", a3.text, a3.latency_ms);

        let _ = std::fs::remove_file(&kv_path);
        assert!(
            a1.text.to_ascii_lowercase().contains("prague"),
            "expected Prague, got {:?}",
            a1.text
        );
        assert!(
            a2.text.to_ascii_lowercase().contains("scylla"),
            "expected ScyllaDB, got {:?}",
            a2.text
        );
        assert!(
            a3.text.to_ascii_lowercase().contains("zig"),
            "expected Zig, got {:?}",
            a3.text
        );
    }
}
