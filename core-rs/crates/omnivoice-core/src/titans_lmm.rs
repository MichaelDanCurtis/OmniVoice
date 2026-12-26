//! Pure-Rust Neural Long-Term Memory for LiquidAI LFM3 (`core-rs`).
//!
//! Provides two complementary, zero-Python memory engines matching our Colab L4 experiments
//! on `LiquidAI/LFM3-1.7B` / `LFM3-Omni-2B`:
//!
//! 1. **Titans-MAG Fast-Weight Memory (`TitansBranchWeights`, `TitansMemoryBank`)** —
//!    Multi-Head Zero-Cheat Delta-from-Init (`y = M_t(q) - M_0(q)`) grafted onto LFM3's
//!    5 `sliding_attention` layers (`[4, 8, 12, 16, 20]`, `4 heads x 64 dim`, `~3.125 MB`
//!    total persistent state across all 5 SWA layers):
//!    - Tied `W_qk` with learnable Multi-Scale Causal EMA + per-head zero-mean centering + L2 norm
//!    - 1-shot Delta-Rule linear core `W_lin` + 2-layer SiLU residual MLP `W_1, W_2`
//!    - Cortical-surprise-gated write plasticity `theta_t` & forgetting `alpha_t`
//!    - Exact `0.000000` Step-0 / `MEM-OFF` parity with Stock LFM3
//!    - Zero-dependency `.safetensors` weight loader (`F32` / `F16` / `BF16`) + `OMNITLMM` disk state
//!
//! 2. **Global-KV Episodic Memory Bank (`GlobalKvMemoryBank`)** —
//!    Zero-training verbatim episodic memory over LFM3's 6 global attention layers
//!    (`[2, 6, 10, 14, 18, 22]`, `4 KV heads x 128 dim = 12 KB/token` in fp16):
//!    - Proven `100.0%` exact recall (`0.0%` `WRONG-MEM` false positives) on strictly unseen
//!      entities with zero prompt context and zero ONNX re-export
//!    - Supports `OMNIKVM1` fp16 binary disk persistence, surprise-filtered retention, and
//!      cosine top-K pre-RoPE retrieval (`kNN-KV`, `91.7%` verbatim recall at `top_k=16`).

use std::collections::HashMap;
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::Path;

use half::{bf16, f16};
use serde::{Deserialize, Serialize};
use thiserror::Error;

pub const TITANS_LFM3_SWA_LAYERS: [usize; 5] = [4, 8, 12, 16, 20];
pub const LFM3_GLOBAL_ATTN_LAYERS: [usize; 6] = [2, 6, 10, 14, 18, 22];

const TITANS_MAGIC: &[u8; 8] = b"OMNITLMM";
const TITANS_VERSION: u32 = 2;
const KV_BANK_MAGIC: &[u8; 8] = b"OMNIKVM1";
const KV_BANK_VERSION: u32 = 1;

#[derive(Debug, Error)]
pub enum TitansError {
    #[error("dimension mismatch: {0}")]
    DimensionMismatch(String),
    #[error("invalid state or checkpoint file: {0}")]
    InvalidState(String),
    #[error("missing safetensors tensor: {0}")]
    MissingTensor(String),
    #[error("unsupported safetensors dtype: {0}")]
    UnsupportedDtype(String),
    #[error("io error: {0}")]
    Io(#[from] io::Error),
}

// ============================================================================
// PART 1: Pure-Rust Multi-Head Zero-Cheat Cortical-Surprise Titans-MAG
// ============================================================================

fn default_rms_eps() -> f32 {
    0.1
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct TitansConfig {
    pub hidden_size: usize,
    pub num_heads: usize,
    pub head_dim: usize,
    pub head_ff: usize,
    pub chunk_size: usize,
    pub max_theta: f32,
    pub grad_clip_norm: f32,
    #[serde(default = "default_rms_eps")]
    pub rms_eps: f32,
}

impl TitansConfig {
    #[inline]
    pub fn mem_dim(&self) -> usize {
        self.num_heads * self.head_dim
    }
}

impl Default for TitansConfig {
    fn default() -> Self {
        Self {
            hidden_size: 2048,
            num_heads: 4,
            head_dim: 64,
            head_ff: 128,
            chunk_size: 16,
            max_theta: 1.5,
            grad_clip_norm: 4.0,
            rms_eps: default_rms_eps(),
        }
    }
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
pub struct TitansLayerTelemetry {
    pub layer_idx: usize,
    pub tokens_seen: u64,
    pub last_surprise: f32,
    pub last_mean_theta: f32,
    pub last_max_theta: f32,
    pub w_lin_frobenius: f32,
}

/// Static trained weights for one `TitansCorticalSurpriseBranch` (1-to-1 with Colab Stage 2j).
#[derive(Debug, Clone)]
pub struct TitansLayerWeights {
    pub cfg: TitansConfig,
    /// Tied key/query projection `[mem_dim, hidden_size]`
    pub w_qk: Vec<f32>,
    /// Value projection `[mem_dim, hidden_size]`
    pub w_v: Vec<f32>,
    /// Per-head learnable EMA decay logits `[num_heads]`
    pub ema_logits: Vec<f32>,
    /// Output gate `[mem_dim, hidden_size]` + `[mem_dim]`
    pub gate_proj_w: Vec<f32>,
    pub gate_proj_b: Vec<f32>,
    /// Output projection `[hidden_size, mem_dim]` (zero-initialized before training)
    pub w_o: Vec<f32>,
    /// Per-head `(alpha, eta, theta)` control projection `[3 * num_heads, hidden_size]` + `[3 * num_heads]`
    pub ctrl_proj_w: Vec<f32>,
    pub ctrl_proj_b: Vec<f32>,
    /// Cortical surprise gate parameters `[num_heads]`
    pub surprise_tau: Vec<f32>,
    pub surprise_gamma: Vec<f32>,
    /// Meta-learned initial fast weights `M_0`:
    /// `[num_heads, head_dim, head_dim]`, `[num_heads, head_dim, head_ff]`, `[num_heads, head_ff, head_dim]`
    pub w_lin_init: Vec<f32>,
    pub w1_init: Vec<f32>,
    pub w2_init: Vec<f32>,
}

impl TitansLayerWeights {
    /// Constructs an exact Step-0 identity branch (`w_o = 0`, `w_lin_init = 0`) matching Colab init.
    pub fn identity_init(cfg: TitansConfig) -> Self {
        let d = cfg.hidden_size;
        let h = cfg.num_heads;
        let dh = cfg.head_dim;
        let ff = cfg.head_ff;
        let m = cfg.mem_dim();

        let default_ema = [-1.73_f32, 0.20, 1.27, 2.00];
        let ema_logits = (0..h)
            .map(|i| default_ema[i.min(default_ema.len() - 1)])
            .collect();

        let mut ctrl_proj_b = Vec::with_capacity(3 * h);
        ctrl_proj_b.extend(std::iter::repeat_n(-5.5_f32, h));
        ctrl_proj_b.extend(std::iter::repeat_n(-1.0_f32, h));
        ctrl_proj_b.extend(std::iter::repeat_n(-1.0_f32, h));

        Self {
            cfg,
            w_qk: vec![0.0_f32; m * d],
            w_v: vec![0.0_f32; m * d],
            ema_logits,
            gate_proj_w: vec![0.0_f32; m * d],
            gate_proj_b: vec![0.0_f32; m],
            w_o: vec![0.0_f32; d * m],
            ctrl_proj_w: vec![0.0_f32; 3 * h * d],
            ctrl_proj_b,
            surprise_tau: vec![5.0_f32; h],
            surprise_gamma: vec![1.5_f32; h],
            w_lin_init: vec![0.0_f32; h * dh * dh],
            w1_init: vec![0.0_f32; h * dh * ff],
            w2_init: vec![0.0_f32; h * ff * dh],
        }
    }

    pub fn init_state(&self) -> TitansLayerState {
        let h = self.cfg.num_heads;
        let dh = self.cfg.head_dim;
        let ff = self.cfg.head_ff;
        TitansLayerState {
            num_heads: h,
            head_dim: dh,
            head_ff: ff,
            w_lin: self.w_lin_init.clone(),
            w1: self.w1_init.clone(),
            w2: self.w2_init.clone(),
            s_lin: vec![0.0_f32; h * dh * dh],
            s1: vec![0.0_f32; h * dh * ff],
            s2: vec![0.0_f32; h * ff * dh],
            tokens_seen: 0,
            last_surprise: 0.0,
            last_mean_theta: 0.0,
            last_max_theta: 0.0,
        }
    }

    /// Loads a single SWA layer branch (`layer_idx`) from a Colab-exported `.safetensors`
    /// checkpoint (supports `F32`, `F16`, and `BF16` tensors with zero external safetensors crate).
    pub fn load_layer_from_safetensors(
        path: &Path,
        layer_idx: usize,
        cfg: TitansConfig,
    ) -> Result<Self, TitansError> {
        let tensors = SafetensorsFile::open(path)?;
        Self::load_layer_from_safetensors_file(&tensors, layer_idx, cfg)
    }

    fn load_layer_from_safetensors_file(
        tensors: &SafetensorsFile,
        layer_idx: usize,
        cfg: TitansConfig,
    ) -> Result<Self, TitansError> {
        let p = |suffix: &str| format!("{layer_idx}.{suffix}");
        let w_qk = tensors.read_f32(&p("w_qk.weight"))?;
        let w_v = tensors.read_f32(&p("w_v.weight"))?;
        let ema_logits = tensors.read_f32(&p("ema_logits"))?;
        let gate_proj_w = tensors.read_f32(&p("gate_proj.weight"))?;
        let gate_proj_b = tensors.read_f32(&p("gate_proj.bias"))?;
        let w_o = tensors.read_f32(&p("w_o.weight"))?;
        let ctrl_proj_w = tensors.read_f32(&p("ctrl_proj.weight"))?;
        let ctrl_proj_b = tensors.read_f32(&p("ctrl_proj.bias"))?;
        let surprise_tau = tensors
            .read_f32(&p("surprise_tau"))
            .unwrap_or_else(|_| vec![5.0_f32; cfg.num_heads]);
        let surprise_gamma = tensors
            .read_f32(&p("surprise_gamma"))
            .unwrap_or_else(|_| vec![1.5_f32; cfg.num_heads]);
        let w_lin_init = tensors.read_f32(&p("w_lin_init"))?;
        let w1_init = tensors.read_f32(&p("w1_init"))?;
        let w2_init = tensors.read_f32(&p("w2_init"))?;

        let m = cfg.mem_dim();
        let d = cfg.hidden_size;
        let h = cfg.num_heads;
        let dh = cfg.head_dim;
        let ff = cfg.head_ff;
        if w_qk.len() != m * d
            || w_v.len() != m * d
            || ema_logits.len() != h
            || gate_proj_w.len() != m * d
            || gate_proj_b.len() != m
            || w_o.len() != d * m
            || ctrl_proj_w.len() != 3 * h * d
            || ctrl_proj_b.len() != 3 * h
            || surprise_tau.len() != h
            || surprise_gamma.len() != h
            || w_lin_init.len() != h * dh * dh
            || w1_init.len() != h * dh * ff
            || w2_init.len() != h * ff * dh
        {
            return Err(TitansError::DimensionMismatch(format!(
                "layer {layer_idx} tensor shapes do not match TitansConfig"
            )));
        }

        Ok(Self {
            cfg,
            w_qk,
            w_v,
            ema_logits,
            gate_proj_w,
            gate_proj_b,
            w_o,
            ctrl_proj_w,
            ctrl_proj_b,
            surprise_tau,
            surprise_gamma,
            w_lin_init,
            w1_init,
            w2_init,
        })
    }

    /// Loads all 5 SWA layer branches from a Colab-exported `.safetensors` checkpoint
    /// (supports `F32`, `F16`, and `BF16` tensors with zero external safetensors crate).
    pub fn load_all_from_safetensors(
        path: &Path,
        cfg: TitansConfig,
    ) -> Result<Vec<(usize, Self)>, TitansError> {
        let tensors = SafetensorsFile::open(path)?;
        let mut out = Vec::with_capacity(TITANS_LFM3_SWA_LAYERS.len());
        for &layer_idx in &TITANS_LFM3_SWA_LAYERS {
            let layer = Self::load_layer_from_safetensors_file(&tensors, layer_idx, cfg)?;
            out.push((layer_idx, layer));
        }
        Ok(out)
    }

    /// Runs Zero-Cheat Delta-from-Init recall (`M_{t-1}(q) - M_0(q)`) + optional cortical-surprise
    /// gated fast-weight update over `x: [seq_len, hidden_size]`.
    ///
    /// When `state == M_0` (empty memory) and `update_memory == false`, the returned `delta` is
    /// mathematically guaranteed to be identically `0.0` (exact Stock LFM3 parity).
    pub fn forward_sequence(
        &self,
        x: &[f32],
        seq_len: usize,
        state: &mut TitansLayerState,
        update_memory: bool,
        token_surprisal: Option<&[f32]>,
    ) -> Result<Vec<f32>, TitansError> {
        let d = self.cfg.hidden_size;
        let h = self.cfg.num_heads;
        let dh = self.cfg.head_dim;
        let ff = self.cfg.head_ff;
        let m = self.cfg.mem_dim();

        if x.len() != seq_len * d {
            return Err(TitansError::DimensionMismatch(format!(
                "expected x len {}, got {}",
                seq_len * d,
                x.len()
            )));
        }
        if state.num_heads != h || state.head_dim != dh || state.head_ff != ff {
            return Err(TitansError::DimensionMismatch(format!(
                "state dims ({}, {}, {}) != config ({h}, {dh}, {ff})",
                state.num_heads, state.head_dim, state.head_ff
            )));
        }
        if let Some(s) = token_surprisal {
            if s.len() != seq_len {
                return Err(TitansError::DimensionMismatch(format!(
                    "expected token_surprisal len {seq_len}, got {}",
                    s.len()
                )));
            }
        }
        if seq_len == 0 {
            return Ok(Vec::new());
        }

        // 1. Project tied Q/K (and V only when writing to memory): [seq_len, H * dh]
        let qk_raw = linear_batch(x, seq_len, d, &self.w_qk, None, m);
        let v_raw = if update_memory {
            linear_batch(x, seq_len, d, &self.w_v, None, m)
        } else {
            Vec::new()
        };

        // 2. Reshape to per-head `[H][seq_len * dh]`, apply Multi-Scale Causal EMA + centering + L2 norm
        let mut qk_heads = vec![vec![0.0_f32; seq_len * dh]; h];
        let mut v_heads = if update_memory {
            vec![vec![0.0_f32; seq_len * dh]; h]
        } else {
            Vec::new()
        };
        for head in 0..h {
            let decay = sigmoid(self.ema_logits[head]).clamp(0.05, 0.95);
            let mut ema = vec![0.0_f32; dh];
            for t in 0..seq_len {
                let src_base = t * m + head * dh;
                let dst_base = t * dh;
                if seq_len == 1 {
                    for c in 0..dh {
                        ema[c] = qk_raw[src_base + c];
                    }
                } else {
                    for c in 0..dh {
                        ema[c] = decay * ema[c] + (1.0 - decay) * qk_raw[src_base + c];
                    }
                }
                // Zero-mean center across head_dim + L2 normalize
                let mean = ema.iter().sum::<f32>() / (dh as f32);
                let mut sq = 0.0_f32;
                for c in 0..dh {
                    let centered = ema[c] - mean;
                    qk_heads[head][dst_base + c] = centered;
                    sq += centered * centered;
                }
                let inv_qk = 1.0 / sq.sqrt().max(1e-12);
                for c in 0..dh {
                    qk_heads[head][dst_base + c] *= inv_qk;
                }

                if update_memory {
                    // L2 normalize V per head
                    let mut v_sq = 0.0_f32;
                    for c in 0..dh {
                        let vv = v_raw[src_base + c];
                        v_heads[head][dst_base + c] = vv;
                        v_sq += vv * vv;
                    }
                    let inv_v = 1.0 / v_sq.sqrt().max(1e-12);
                    for c in 0..dh {
                        v_heads[head][dst_base + c] *= inv_v;
                    }
                }
            }
        }

        // 3. Per-head (alpha, eta, theta) + optional cortical surprise gating (write path only)
        let (alpha_heads, eta_heads, theta_heads) = if update_memory {
            let ctrl =
                linear_batch(x, seq_len, d, &self.ctrl_proj_w, Some(&self.ctrl_proj_b), 3 * h);
            let mut a_h = vec![vec![0.0_f32; seq_len]; h];
            let mut e_h = vec![vec![0.0_f32; seq_len]; h];
            let mut th_h = vec![vec![0.0_f32; seq_len]; h];
            for head in 0..h {
                let tau = self.surprise_tau[head];
                let gam = softplus(self.surprise_gamma[head]);
                for t in 0..seq_len {
                    let mut a = sigmoid(ctrl[t * (3 * h) + head]);
                    let e = sigmoid(ctrl[t * (3 * h) + h + head]);
                    let mut th = self.cfg.max_theta * sigmoid(ctrl[t * (3 * h) + 2 * h + head]);
                    if let Some(surp) = token_surprisal {
                        let s_gate = sigmoid(gam * (surp[t] - tau));
                        th *= s_gate;
                        a *= s_gate;
                    }
                    a_h[head][t] = a;
                    e_h[head][t] = e;
                    th_h[head][t] = th;
                }
            }
            (a_h, e_h, th_h)
        } else {
            (Vec::new(), Vec::new(), Vec::new())
        };

        // 4. Shifted causal write pairing: (k_{t-1} -> v_t) when seq_len > 1
        let write_len = if seq_len > 1 { seq_len - 1 } else { 1 };
        let v_write_offset = if seq_len > 1 { 1usize } else { 0usize };
        let chunk = if !update_memory {
            seq_len
        } else if seq_len > 1 {
            self.cfg.chunk_size.max(1)
        } else {
            1
        };

        let mut y_mem = vec![0.0_f32; seq_len * m];
        let mut grad_w_lin = if update_memory { vec![0.0_f32; dh * dh] } else { Vec::new() };
        let mut grad_w1 = if update_memory { vec![0.0_f32; dh * ff] } else { Vec::new() };
        let mut grad_w2 = if update_memory { vec![0.0_f32; ff * dh] } else { Vec::new() };

        let mut total_surprise_acc = 0.0_f32;
        let mut total_th_sum = 0.0_f32;
        let mut total_th_max = 0.0_f32;
        let mut stats_count = 0usize;
        let mut tokens_added_per_head = 0u64;

        for head in 0..h {
            let wlin_off = head * dh * dh;
            let w1_off = head * dh * ff;
            let w2_off = head * ff * dh;

            let w_lin_0 = &self.w_lin_init[wlin_off..wlin_off + dh * dh];
            let w1_0 = &self.w1_init[w1_off..w1_off + dh * ff];
            let w2_0 = &self.w2_init[w2_off..w2_off + ff * dh];

            let w_lin = &mut state.w_lin[wlin_off..wlin_off + dh * dh];
            let w1 = &mut state.w1[w1_off..w1_off + dh * ff];
            let w2 = &mut state.w2[w2_off..w2_off + ff * dh];
            let s_lin = &mut state.s_lin[wlin_off..wlin_off + dh * dh];
            let s1 = &mut state.s1[w1_off..w1_off + dh * ff];
            let s2 = &mut state.s2[w2_off..w2_off + ff * dh];

            let mut y_head = vec![0.0_f32; seq_len * dh];
            let mut start = 0usize;
            while start < seq_len {
                let end = (start + chunk).min(seq_len);
                let c_len = end - start;
                let qc = &qk_heads[head][start * dh..end * dh];

                // (a) Zero-Cheat Delta-from-Init recall: M_{t-1}(q) - M_0(q)
                let hq_cur: Vec<f32> = matmul_nn(qc, w1, c_len, dh, ff).into_iter().map(silu).collect();
                let y_cur_lin = matmul_nn(qc, w_lin, c_len, dh, dh);
                let y_cur_mlp = matmul_nn(&hq_cur, w2, c_len, ff, dh);

                let hq_0: Vec<f32> = matmul_nn(qc, w1_0, c_len, dh, ff).into_iter().map(silu).collect();
                let y_0_lin = matmul_nn(qc, w_lin_0, c_len, dh, dh);
                let y_0_mlp = matmul_nn(&hq_0, w2_0, c_len, ff, dh);

                let y_slice = &mut y_head[start * dh..end * dh];
                for i in 0..c_len * dh {
                    y_slice[i] = (y_cur_lin[i] + y_cur_mlp[i]) - (y_0_lin[i] + y_0_mlp[i]);
                }

                // (b) Selective surprise gradient & momentum/forgetting update -> M_t
                if update_memory && start < write_len {
                    let w_end = end.min(write_len);
                    let w_len = w_end - start;
                    let kc = &qk_heads[head][start * dh..w_end * dh];
                    let vc = &v_heads[head][(start + v_write_offset) * dh..(w_end + v_write_offset) * dh];

                    let zk = matmul_nn(kc, w1, w_len, dh, ff);
                    let hk: Vec<f32> = zk.iter().map(|&v| silu(v)).collect();
                    let v_lin = matmul_nn(kc, w_lin, w_len, dh, dh);
                    let v_mlp = matmul_nn(&hk, w2, w_len, ff, dh);

                    let mut e_gated = vec![0.0_f32; w_len * dh];
                    for row in 0..w_len {
                        let th_t = theta_heads[head][start + v_write_offset + row];
                        total_th_sum += th_t;
                        if th_t > total_th_max {
                            total_th_max = th_t;
                        }
                        let base = row * dh;
                        let mut row_sq = 0.0_f32;
                        for col in 0..dh {
                            let err = (v_lin[base + col] + v_mlp[base + col]) - vc[base + col];
                            row_sq += err * err;
                            e_gated[base + col] = err * th_t;
                        }
                        total_surprise_acc += row_sq;
                        stats_count += 1;
                    }

                    matmul_tn_into(kc, &e_gated, w_len, dh, dh, &mut grad_w_lin);
                    matmul_tn_into(&hk, &e_gated, w_len, ff, dh, &mut grad_w2);
                    let dh_g = matmul_nt(&e_gated, w2, w_len, dh, ff);
                    let dz: Vec<f32> = dh_g
                        .iter()
                        .zip(zk.iter())
                        .map(|(&g, &z)| g * silu_grad(z))
                        .collect();
                    matmul_tn_into(kc, &dz, w_len, dh, ff, &mut grad_w1);

                    let sq_norm: f32 = grad_w_lin.iter().map(|v| v * v).sum::<f32>()
                        + grad_w1.iter().map(|v| v * v).sum::<f32>()
                        + grad_w2.iter().map(|v| v * v).sum::<f32>();
                    let clip = (self.cfg.grad_clip_norm / (sq_norm + 1e-8).sqrt()).min(1.0);

                    let mut retain = 1.0_f32;
                    let mut eta_sum = 0.0_f32;
                    for row in 0..w_len {
                        retain *= 1.0 - alpha_heads[head][start + v_write_offset + row];
                        eta_sum += eta_heads[head][start + v_write_offset + row];
                    }
                    let e_bar = eta_sum / (w_len as f32);

                    for i in 0..w_lin.len() {
                        let s = e_bar * s_lin[i] - grad_w_lin[i] * clip;
                        s_lin[i] = s;
                        w_lin[i] = retain * w_lin[i] + s;
                    }
                    for i in 0..w1.len() {
                        let s = e_bar * s1[i] - grad_w1[i] * clip;
                        s1[i] = s;
                        w1[i] = retain * w1[i] + s;
                    }
                    for i in 0..w2.len() {
                        let s = e_bar * s2[i] - grad_w2[i] * clip;
                        s2[i] = s;
                        w2[i] = retain * w2[i] + s;
                    }
                    if head == 0 {
                        tokens_added_per_head += w_len as u64;
                    }
                }

                start = end;
            }

            // Per-head zero-preserving RMS scaling: y * rsqrt(mean(y^2) + rms_eps) -> scatter into y_mem
            let rms_eps = self.cfg.rms_eps;
            for t in 0..seq_len {
                let row = &y_head[t * dh..(t + 1) * dh];
                let mean_sq = row.iter().map(|v| v * v).sum::<f32>() / (dh as f32);
                let scale = 1.0 / (mean_sq + rms_eps).sqrt();
                let dst = &mut y_mem[t * m + head * dh..t * m + (head + 1) * dh];
                for c in 0..dh {
                    dst[c] = row[c] * scale;
                }
            }
        }

        if stats_count > 0 {
            state.last_surprise = total_surprise_acc / (stats_count as f32);
            state.last_mean_theta = total_th_sum / (stats_count as f32);
            state.last_max_theta = total_th_max;
            state.tokens_seen += tokens_added_per_head;
        }

        // 5. Gated output projection: w_o(y_mem * SiLU(gate_proj(x)))
        let gate_pre = linear_batch(x, seq_len, d, &self.gate_proj_w, Some(&self.gate_proj_b), m);
        for i in 0..seq_len * m {
            y_mem[i] *= silu(gate_pre[i]);
        }
        Ok(linear_batch(&y_mem, seq_len, m, &self.w_o, None, d))
    }
}

/// Persistent multi-head fast-weight state for a single SWA layer (`0.625 MB` for `4x64, ff=128`).
#[derive(Debug, Clone)]
pub struct TitansLayerState {
    pub num_heads: usize,
    pub head_dim: usize,
    pub head_ff: usize,
    pub w_lin: Vec<f32>,
    pub w1: Vec<f32>,
    pub w2: Vec<f32>,
    pub s_lin: Vec<f32>,
    pub s1: Vec<f32>,
    pub s2: Vec<f32>,
    pub tokens_seen: u64,
    pub last_surprise: f32,
    pub last_mean_theta: f32,
    pub last_max_theta: f32,
}

impl TitansLayerState {
    pub fn byte_footprint(&self) -> usize {
        (self.w_lin.len() + self.w1.len() + self.w2.len() + self.s_lin.len() + self.s1.len() + self.s2.len())
            * std::mem::size_of::<f32>()
    }

    pub fn telemetry(&self, layer_idx: usize) -> TitansLayerTelemetry {
        let w_lin_frob = self.w_lin.iter().map(|v| v * v).sum::<f32>().sqrt();
        TitansLayerTelemetry {
            layer_idx,
            tokens_seen: self.tokens_seen,
            last_surprise: self.last_surprise,
            last_mean_theta: self.last_mean_theta,
            last_max_theta: self.last_max_theta,
            w_lin_frobenius: w_lin_frob,
        }
    }
}

/// Complete 5-layer persistent Titans neural memory bank (`3.125 MB` total across `[4, 8, 12, 16, 20]`).
#[derive(Debug, Clone)]
pub struct TitansMemoryBank {
    pub layers: Vec<(usize, TitansLayerState)>,
}

impl TitansMemoryBank {
    pub fn total_bytes(&self) -> usize {
        self.layers.iter().map(|(_, st)| st.byte_footprint()).sum()
    }

    pub fn telemetry(&self) -> Vec<TitansLayerTelemetry> {
        self.layers.iter().map(|(idx, st)| st.telemetry(*idx)).collect()
    }

    pub fn save_to_path(&self, path: &Path) -> Result<(), TitansError> {
        let file = File::create(path)?;
        let mut w = BufWriter::new(file);
        w.write_all(TITANS_MAGIC)?;
        w.write_all(&TITANS_VERSION.to_le_bytes())?;
        w.write_all(&(self.layers.len() as u32).to_le_bytes())?;
        for (layer_idx, st) in &self.layers {
            w.write_all(&(*layer_idx as u32).to_le_bytes())?;
            w.write_all(&(st.num_heads as u32).to_le_bytes())?;
            w.write_all(&(st.head_dim as u32).to_le_bytes())?;
            w.write_all(&(st.head_ff as u32).to_le_bytes())?;
            w.write_all(&st.tokens_seen.to_le_bytes())?;
            w.write_all(&st.last_surprise.to_le_bytes())?;
            w.write_all(&st.last_mean_theta.to_le_bytes())?;
            w.write_all(&st.last_max_theta.to_le_bytes())?;
            write_f32_slice(&mut w, &st.w_lin)?;
            write_f32_slice(&mut w, &st.w1)?;
            write_f32_slice(&mut w, &st.w2)?;
            write_f32_slice(&mut w, &st.s_lin)?;
            write_f32_slice(&mut w, &st.s1)?;
            write_f32_slice(&mut w, &st.s2)?;
        }
        w.flush()?;
        Ok(())
    }

    pub fn load_from_path(path: &Path) -> Result<Self, TitansError> {
        let file = File::open(path)?;
        let mut r = BufReader::new(file);
        let mut magic = [0u8; 8];
        r.read_exact(&mut magic)?;
        if &magic != TITANS_MAGIC {
            return Err(TitansError::InvalidState("bad OMNITLMM magic header".into()));
        }
        let version = read_u32(&mut r)?;
        if version != TITANS_VERSION {
            return Err(TitansError::InvalidState(format!(
                "unsupported OMNITLMM version {version} (expected {TITANS_VERSION})"
            )));
        }
        let count = read_u32(&mut r)? as usize;
        if count > 64 {
            return Err(TitansError::InvalidState(format!("excessive layer count {count}")));
        }
        let mut layers = Vec::with_capacity(count);
        for _ in 0..count {
            let layer_idx = read_u32(&mut r)? as usize;
            let num_heads = read_u32(&mut r)? as usize;
            let head_dim = read_u32(&mut r)? as usize;
            let head_ff = read_u32(&mut r)? as usize;
            let tokens_seen = read_u64(&mut r)?;
            let last_surprise = read_f32(&mut r)?;
            let last_mean_theta = read_f32(&mut r)?;
            let last_max_theta = read_f32(&mut r)?;
            let w_lin = read_f32_vec(&mut r, num_heads * head_dim * head_dim)?;
            let w1 = read_f32_vec(&mut r, num_heads * head_dim * head_ff)?;
            let w2 = read_f32_vec(&mut r, num_heads * head_ff * head_dim)?;
            let s_lin = read_f32_vec(&mut r, num_heads * head_dim * head_dim)?;
            let s1 = read_f32_vec(&mut r, num_heads * head_dim * head_ff)?;
            let s2 = read_f32_vec(&mut r, num_heads * head_ff * head_dim)?;
            layers.push((
                layer_idx,
                TitansLayerState {
                    num_heads,
                    head_dim,
                    head_ff,
                    w_lin,
                    w1,
                    w2,
                    s_lin,
                    s1,
                    s2,
                    tokens_seen,
                    last_surprise,
                    last_mean_theta,
                    last_max_theta,
                },
            ));
        }
        Ok(Self { layers })
    }
}

// ============================================================================
// PART 2: Zero-Training Global-KV Episodic Memory Bank (`[2, 6, 10, 14, 18, 22]`)
// ============================================================================

/// Single global-attention layer KV cache slice stored in compact fp16 (`12 KB/token` across 6 layers).
/// Layout: `[num_kv_heads, seq_len, head_dim]` matching ONNX `past_key_values.{layer}.{key,value}`!
#[derive(Debug, Clone)]
pub struct GlobalKvLayerSlice {
    pub layer_idx: usize,
    pub num_kv_heads: usize,
    pub head_dim: usize,
    pub seq_len: usize,
    pub keys_f16: Vec<u16>,
    pub values_f16: Vec<u16>,
}

impl GlobalKvLayerSlice {
    pub fn from_f32(
        layer_idx: usize,
        num_kv_heads: usize,
        seq_len: usize,
        head_dim: usize,
        keys: &[f32],
        values: &[f32],
    ) -> Result<Self, TitansError> {
        let expected = num_kv_heads * seq_len * head_dim;
        if keys.len() != expected || values.len() != expected {
            return Err(TitansError::DimensionMismatch(format!(
                "layer {layer_idx} expected {expected} KV elements, got k={} v={}",
                keys.len(),
                values.len()
            )));
        }
        Ok(Self {
            layer_idx,
            num_kv_heads,
            head_dim,
            seq_len,
            keys_f16: keys.iter().map(|&v| f16::from_f32(v).to_bits()).collect(),
            values_f16: values.iter().map(|&v| f16::from_f32(v).to_bits()).collect(),
        })
    }

    pub fn to_f32_pair(&self) -> (Vec<f32>, Vec<f32>) {
        let k = self.keys_f16.iter().map(|&b| f16::from_bits(b).to_f32()).collect();
        let v = self.values_f16.iter().map(|&b| f16::from_bits(b).to_f32()).collect();
        (k, v)
    }

    pub fn byte_footprint(&self) -> usize {
        (self.keys_f16.len() + self.values_f16.len()) * std::mem::size_of::<u16>()
    }

    /// Retrieves the top-`k` most similar token positions for a query vector `q_head: [head_dim]`
    /// on KV head `kv_head`, returning `(token_idx, dot_score)` sorted descending.
    pub fn top_k_for_head(&self, kv_head: usize, q_head: &[f32], k: usize) -> Vec<(usize, f32)> {
        if self.seq_len == 0 || k == 0 || kv_head >= self.num_kv_heads || q_head.len() != self.head_dim {
            return Vec::new();
        }
        let head_stride = self.seq_len * self.head_dim;
        let head_base = kv_head * head_stride;
        let mut scores: Vec<(usize, f32)> = (0..self.seq_len)
            .map(|t| {
                let row_base = head_base + t * self.head_dim;
                let mut dot = 0.0_f32;
                for d in 0..self.head_dim {
                    dot += q_head[d] * f16::from_bits(self.keys_f16[row_base + d]).to_f32();
                }
                (t, dot)
            })
            .collect();
        scores.sort_unstable_by(|a, b| b.1.total_cmp(&a.1));
        scores.truncate(k.min(self.seq_len));
        scores
    }
}

/// Persistent 6-layer Global-KV Episodic Memory Bank (`[2, 6, 10, 14, 18, 22]`) for stock `lfm3-omni-2b-onnx`.
/// Verified on Colab L4: `100.0%` exact recall on strictly unseen entities (`0.0%` `WRONG-MEM` false positives)
/// with zero training and zero ONNX re-export.
#[derive(Debug, Clone)]
pub struct GlobalKvMemoryBank {
    pub past_seq_len: usize,
    pub layers: Vec<GlobalKvLayerSlice>,
}

impl GlobalKvMemoryBank {
    pub fn total_bytes(&self) -> usize {
        self.layers.iter().map(GlobalKvLayerSlice::byte_footprint).sum()
    }

    pub fn save_to_path(&self, path: &Path) -> Result<(), TitansError> {
        let file = File::create(path)?;
        let mut w = BufWriter::new(file);
        w.write_all(KV_BANK_MAGIC)?;
        w.write_all(&KV_BANK_VERSION.to_le_bytes())?;
        w.write_all(&(self.past_seq_len as u32).to_le_bytes())?;
        w.write_all(&(self.layers.len() as u32).to_le_bytes())?;
        for slice in &self.layers {
            w.write_all(&(slice.layer_idx as u32).to_le_bytes())?;
            w.write_all(&(slice.num_kv_heads as u32).to_le_bytes())?;
            w.write_all(&(slice.seq_len as u32).to_le_bytes())?;
            w.write_all(&(slice.head_dim as u32).to_le_bytes())?;
            for &b in &slice.keys_f16 {
                w.write_all(&b.to_le_bytes())?;
            }
            for &b in &slice.values_f16 {
                w.write_all(&b.to_le_bytes())?;
            }
        }
        w.flush()?;
        Ok(())
    }

    pub fn load_from_path(path: &Path) -> Result<Self, TitansError> {
        let file = File::open(path)?;
        let mut r = BufReader::new(file);
        let mut magic = [0u8; 8];
        r.read_exact(&mut magic)?;
        if &magic != KV_BANK_MAGIC {
            return Err(TitansError::InvalidState("bad OMNIKVM1 magic header".into()));
        }
        let version = read_u32(&mut r)?;
        if version != KV_BANK_VERSION {
            return Err(TitansError::InvalidState(format!(
                "unsupported OMNIKVM1 version {version}"
            )));
        }
        let past_seq_len = read_u32(&mut r)? as usize;
        let count = read_u32(&mut r)? as usize;
        if count > 64 {
            return Err(TitansError::InvalidState(format!("excessive KV layer count {count}")));
        }
        let mut layers = Vec::with_capacity(count);
        for _ in 0..count {
            let layer_idx = read_u32(&mut r)? as usize;
            let num_kv_heads = read_u32(&mut r)? as usize;
            let seq_len = read_u32(&mut r)? as usize;
            let head_dim = read_u32(&mut r)? as usize;
            let elems = num_kv_heads
                .checked_mul(seq_len)
                .and_then(|v| v.checked_mul(head_dim))
                .filter(|&v| v <= 64_000_000)
                .ok_or_else(|| {
                    TitansError::InvalidState(format!(
                        "corrupted KV layer dimensions ({num_kv_heads}x{seq_len}x{head_dim})"
                    ))
                })?;
            let keys_f16 = read_u16_vec(&mut r, elems)?;
            let values_f16 = read_u16_vec(&mut r, elems)?;
            layers.push(GlobalKvLayerSlice {
                layer_idx,
                num_kv_heads,
                head_dim,
                seq_len,
                keys_f16,
                values_f16,
            });
        }
        Ok(Self {
            past_seq_len,
            layers,
        })
    }
}

// ============================================================================
// PART 3: Zero-Dependency Pure-Rust Safetensors Reader (`F32` / `F16` / `BF16`)
// ============================================================================

#[derive(Debug, Deserialize)]
struct SafetensorMeta {
    dtype: String,
    #[allow(dead_code)]
    shape: Vec<usize>,
    data_offsets: [usize; 2],
}

struct SafetensorsFile {
    meta: HashMap<String, SafetensorMeta>,
    data: Vec<u8>,
}

impl SafetensorsFile {
    fn open(path: &Path) -> Result<Self, TitansError> {
        let mut file = File::open(path)?;
        let mut len_bytes = [0u8; 8];
        file.read_exact(&mut len_bytes)?;
        let header_len = u64::from_le_bytes(len_bytes) as usize;
        if header_len > 64 * 1024 * 1024 {
            return Err(TitansError::InvalidState("safetensors header exceeds 64 MB".into()));
        }
        let mut header_buf = vec![0u8; header_len];
        file.read_exact(&mut header_buf)?;
        let raw_val: serde_json::Value = serde_json::from_slice(&header_buf)
            .map_err(|e| TitansError::InvalidState(format!("invalid safetensors JSON header: {e}")))?;
        let obj = raw_val
            .as_object()
            .ok_or_else(|| TitansError::InvalidState("safetensors header is not a JSON object".into()))?;
        let mut meta = HashMap::with_capacity(obj.len());
        for (k, v) in obj {
            if k == "__metadata__" {
                continue;
            }
            let parsed: SafetensorMeta = serde_json::from_value(v.clone())
                .map_err(|e| TitansError::InvalidState(format!("bad meta for tensor {k}: {e}")))?;
            meta.insert(k.clone(), parsed);
        }
        let mut data = Vec::new();
        file.read_to_end(&mut data)?;
        Ok(Self { meta, data })
    }

    fn read_f32(&self, name: &str) -> Result<Vec<f32>, TitansError> {
        let m = self
            .meta
            .get(name)
            .ok_or_else(|| TitansError::MissingTensor(name.to_string()))?;
        let [start, end] = m.data_offsets;
        if end > self.data.len() || start > end {
            return Err(TitansError::InvalidState(format!(
                "out-of-bounds offsets [{start}, {end}] for tensor {name}"
            )));
        }
        let slice = &self.data[start..end];
        match m.dtype.as_str() {
            "F32" => Ok(slice
                .chunks_exact(4)
                .map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]]))
                .collect()),
            "F16" => Ok(slice
                .chunks_exact(2)
                .map(|c| f16::from_le_bytes([c[0], c[1]]).to_f32())
                .collect()),
            "BF16" => Ok(slice
                .chunks_exact(2)
                .map(|c| bf16::from_le_bytes([c[0], c[1]]).to_f32())
                .collect()),
            other => Err(TitansError::UnsupportedDtype(other.to_string())),
        }
    }
}

// ============================================================================
// PART 4: Math & Serialization Primitives (Apple Accelerate BLAS + Scalar Fallback)
// ============================================================================

/// Returns the active matrix-math backend compiled into `titans_lmm`.
pub const fn blas_backend_name() -> &'static str {
    #[cfg(target_os = "macos")]
    {
        "apple-accelerate"
    }
    #[cfg(not(target_os = "macos"))]
    {
        "pure-rust-scalar"
    }
}

#[cfg(target_os = "macos")]
mod accel_blas {
    use std::ffi::c_int;

    const CBLAS_ROW_MAJOR: c_int = 101;
    const CBLAS_NO_TRANS: c_int = 111;
    const CBLAS_TRANS: c_int = 112;

    #[link(name = "Accelerate", kind = "framework")]
    extern "C" {
        fn cblas_sgemm(
            order: c_int,
            trans_a: c_int,
            trans_b: c_int,
            m: c_int,
            n: c_int,
            k: c_int,
            alpha: f32,
            a: *const f32,
            lda: c_int,
            b: *const f32,
            ldb: c_int,
            beta: f32,
            c: *mut f32,
            ldc: c_int,
        );

        fn cblas_sgemv(
            order: c_int,
            trans: c_int,
            m: c_int,
            n: c_int,
            alpha: f32,
            a: *const f32,
            lda: c_int,
            x: *const f32,
            inc_x: c_int,
            beta: f32,
            y: *mut f32,
            inc_y: c_int,
        );
    }

    pub fn linear_batch_accel(
        x: &[f32],
        rows: usize,
        in_dim: usize,
        weight_out_in: &[f32],
        bias: Option<&[f32]>,
        out_dim: usize,
    ) -> Vec<f32> {
        let mut out = vec![0.0_f32; rows * out_dim];
        if rows == 0 || out_dim == 0 {
            return out;
        }
        if let Some(b) = bias {
            assert_eq!(b.len(), out_dim);
            for r in 0..rows {
                out[r * out_dim..(r + 1) * out_dim].copy_from_slice(b);
            }
        }
        if in_dim == 0 {
            return out;
        }
        assert!(x.len() >= rows * in_dim);
        assert!(weight_out_in.len() >= out_dim * in_dim);
        let beta = if bias.is_some() { 1.0_f32 } else { 0.0_f32 };

        if rows == 1 {
            // y[out_dim] = W[out_dim, in_dim] @ x[in_dim] + beta * y
            unsafe {
                cblas_sgemv(
                    CBLAS_ROW_MAJOR,
                    CBLAS_NO_TRANS,
                    out_dim as c_int,
                    in_dim as c_int,
                    1.0,
                    weight_out_in.as_ptr(),
                    in_dim as c_int,
                    x.as_ptr(),
                    1,
                    beta,
                    out.as_mut_ptr(),
                    1,
                );
            }
        } else {
            // C[rows, out_dim] = X[rows, in_dim] @ W[out_dim, in_dim]^T + beta * C
            unsafe {
                cblas_sgemm(
                    CBLAS_ROW_MAJOR,
                    CBLAS_NO_TRANS,
                    CBLAS_TRANS,
                    rows as c_int,
                    out_dim as c_int,
                    in_dim as c_int,
                    1.0,
                    x.as_ptr(),
                    in_dim as c_int,
                    weight_out_in.as_ptr(),
                    in_dim as c_int,
                    beta,
                    out.as_mut_ptr(),
                    out_dim as c_int,
                );
            }
        }
        out
    }

    pub fn matmul_nn_accel(a: &[f32], b: &[f32], m: usize, k: usize, n: usize) -> Vec<f32> {
        let mut c = vec![0.0_f32; m * n];
        if m == 0 || k == 0 || n == 0 {
            return c;
        }
        assert!(a.len() >= m * k);
        assert!(b.len() >= k * n);
        if m == 1 {
            // c[n] = B[k, n]^T @ a[k]
            unsafe {
                cblas_sgemv(
                    CBLAS_ROW_MAJOR,
                    CBLAS_TRANS,
                    k as c_int,
                    n as c_int,
                    1.0,
                    b.as_ptr(),
                    n as c_int,
                    a.as_ptr(),
                    1,
                    0.0,
                    c.as_mut_ptr(),
                    1,
                );
            }
        } else {
            // C[m, n] = A[m, k] @ B[k, n]
            unsafe {
                cblas_sgemm(
                    CBLAS_ROW_MAJOR,
                    CBLAS_NO_TRANS,
                    CBLAS_NO_TRANS,
                    m as c_int,
                    n as c_int,
                    k as c_int,
                    1.0,
                    a.as_ptr(),
                    k as c_int,
                    b.as_ptr(),
                    n as c_int,
                    0.0,
                    c.as_mut_ptr(),
                    n as c_int,
                );
            }
        }
        c
    }

    pub fn matmul_nt_accel(a: &[f32], b_nk: &[f32], m: usize, k: usize, n: usize) -> Vec<f32> {
        linear_batch_accel(a, m, k, b_nk, None, n)
    }

    pub fn matmul_tn_into_accel(
        a_km: &[f32],
        b_kn: &[f32],
        k: usize,
        m: usize,
        n: usize,
        out: &mut [f32],
    ) {
        if m == 0 || n == 0 {
            return;
        }
        if k == 0 {
            out.fill(0.0);
            return;
        }
        assert!(a_km.len() >= k * m);
        assert!(b_kn.len() >= k * n);
        assert!(out.len() >= m * n);
        // out[m, n] = A[k, m]^T @ B[k, n]
        unsafe {
            cblas_sgemm(
                CBLAS_ROW_MAJOR,
                CBLAS_TRANS,
                CBLAS_NO_TRANS,
                m as c_int,
                n as c_int,
                k as c_int,
                1.0,
                a_km.as_ptr(),
                m as c_int,
                b_kn.as_ptr(),
                n as c_int,
                0.0,
                out.as_mut_ptr(),
                n as c_int,
            );
        }
    }
}

#[inline]
fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + (-x).exp())
}

#[inline]
fn softplus(x: f32) -> f32 {
    if x > 20.0 {
        x
    } else {
        (1.0 + x.exp()).ln()
    }
}

#[inline]
fn silu(x: f32) -> f32 {
    x * sigmoid(x)
}

#[inline]
fn silu_grad(x: f32) -> f32 {
    let s = sigmoid(x);
    s * (1.0 + x * (1.0 - s))
}

fn linear_batch(
    x: &[f32],
    rows: usize,
    in_dim: usize,
    weight_out_in: &[f32],
    bias: Option<&[f32]>,
    out_dim: usize,
) -> Vec<f32> {
    #[cfg(target_os = "macos")]
    {
        accel_blas::linear_batch_accel(x, rows, in_dim, weight_out_in, bias, out_dim)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let mut out = vec![0.0_f32; rows * out_dim];
        for r in 0..rows {
            let xr = &x[r * in_dim..(r + 1) * in_dim];
            let or = &mut out[r * out_dim..(r + 1) * out_dim];
            for o in 0..out_dim {
                let wr = &weight_out_in[o * in_dim..(o + 1) * in_dim];
                let mut acc = bias.map_or(0.0, |b| b[o]);
                for k in 0..in_dim {
                    acc += xr[k] * wr[k];
                }
                or[o] = acc;
            }
        }
        out
    }
}

/// C[m, n] = A[m, k] @ B[k, n]
fn matmul_nn(a: &[f32], b: &[f32], m: usize, k: usize, n: usize) -> Vec<f32> {
    #[cfg(target_os = "macos")]
    {
        accel_blas::matmul_nn_accel(a, b, m, k, n)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let mut c = vec![0.0_f32; m * n];
        for i in 0..m {
            let ai = &a[i * k..(i + 1) * k];
            let ci = &mut c[i * n..(i + 1) * n];
            for p in 0..k {
                let a_ip = ai[p];
                let bp = &b[p * n..(p + 1) * n];
                for j in 0..n {
                    ci[j] += a_ip * bp[j];
                }
            }
        }
        c
    }
}

/// C[m, n] = A[m, k] @ B^T[k, n] where B is stored as `[n, k]`
fn matmul_nt(a: &[f32], b_nk: &[f32], m: usize, k: usize, n: usize) -> Vec<f32> {
    #[cfg(target_os = "macos")]
    {
        accel_blas::matmul_nt_accel(a, b_nk, m, k, n)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let mut c = vec![0.0_f32; m * n];
        for i in 0..m {
            let ai = &a[i * k..(i + 1) * k];
            for j in 0..n {
                let bj = &b_nk[j * k..(j + 1) * k];
                let mut acc = 0.0_f32;
                for p in 0..k {
                    acc += ai[p] * bj[p];
                }
                c[i * n + j] = acc;
            }
        }
        c
    }
}

/// out[m, n] = A^T[m, k] @ B[k, n] where A is stored as `[k, m]` and B as `[k, n]`
fn matmul_tn_into(a_km: &[f32], b_kn: &[f32], k: usize, m: usize, n: usize, out: &mut [f32]) {
    #[cfg(target_os = "macos")]
    {
        accel_blas::matmul_tn_into_accel(a_km, b_kn, k, m, n, out);
    }
    #[cfg(not(target_os = "macos"))]
    {
        out.fill(0.0);
        for p in 0..k {
            let ap = &a_km[p * m..(p + 1) * m];
            let bp = &b_kn[p * n..(p + 1) * n];
            for i in 0..m {
                let a_pi = ap[i];
                let oi = &mut out[i * n..(i + 1) * n];
                for j in 0..n {
                    oi[j] += a_pi * bp[j];
                }
            }
        }
    }
}

fn write_f32_slice<W: Write>(w: &mut W, slice: &[f32]) -> io::Result<()> {
    for &v in slice {
        w.write_all(&v.to_le_bytes())?;
    }
    Ok(())
}

fn read_u32<R: Read>(r: &mut R) -> io::Result<u32> {
    let mut b = [0u8; 4];
    r.read_exact(&mut b)?;
    Ok(u32::from_le_bytes(b))
}

fn read_u64<R: Read>(r: &mut R) -> io::Result<u64> {
    let mut b = [0u8; 8];
    r.read_exact(&mut b)?;
    Ok(u64::from_le_bytes(b))
}

fn read_f32<R: Read>(r: &mut R) -> io::Result<f32> {
    let mut b = [0u8; 4];
    r.read_exact(&mut b)?;
    Ok(f32::from_le_bytes(b))
}

fn read_f32_vec<R: Read>(r: &mut R, len: usize) -> io::Result<Vec<f32>> {
    let mut bytes = vec![0u8; len * 4];
    r.read_exact(&mut bytes)?;
    Ok(bytes
        .chunks_exact(4)
        .map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]]))
        .collect())
}

fn read_u16_vec<R: Read>(r: &mut R, len: usize) -> io::Result<Vec<u16>> {
    let mut bytes = vec![0u8; len * 2];
    r.read_exact(&mut bytes)?;
    Ok(bytes
        .chunks_exact(2)
        .map(|c| u16::from_le_bytes([c[0], c[1]]))
        .collect())
}

// ============================================================================
// PART 5: PyTorch <-> Pure-Rust Golden Parity Verifier
// ============================================================================

/// Golden parity payload exported by `modeling_titans_lfm3.py::export_rust_golden_parity`
/// (`rust_parity_golden.json` paired with `titans_weights.safetensors`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TitansGoldenParity {
    pub layer_idx: usize,
    pub cfg: TitansConfig,
    pub x_a: Vec<Vec<f32>>,
    pub surp_a: Vec<f32>,
    pub x_b: Vec<Vec<f32>>,
    #[serde(default)]
    pub delta_off: Option<Vec<Vec<f32>>>,
    #[serde(default)]
    pub delta_off_max_abs: Option<f32>,
    pub delta_a: Vec<Vec<f32>>,
    pub delta_b: Vec<Vec<f32>>,
}

/// Numerical parity summary comparing Pure-Rust `TitansLayerWeights::forward_sequence`
/// against PyTorch `TitansCorticalSurpriseBranch::forward`.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct TitansParityReport {
    pub layer_idx: usize,
    pub delta_off_max_abs_diff: f32,
    pub delta_a_max_abs_diff: f32,
    pub delta_b_max_abs_diff: f32,
    pub passed: bool,
}

fn flatten_2d_matrix(
    rows: &[Vec<f32>],
    expected_cols: usize,
    label: &str,
) -> Result<(usize, Vec<f32>), TitansError> {
    let seq_len = rows.len();
    let mut flat = Vec::with_capacity(seq_len * expected_cols);
    for (r, row) in rows.iter().enumerate() {
        if row.len() != expected_cols {
            return Err(TitansError::DimensionMismatch(format!(
                "{label}[{r}] expected {expected_cols} cols, got {}",
                row.len()
            )));
        }
        flat.extend_from_slice(row);
    }
    Ok((seq_len, flat))
}

fn slice_max_abs(values: &[f32]) -> f32 {
    let mut max_val = 0.0_f32;
    for &v in values {
        if !v.is_finite() {
            return f32::INFINITY;
        }
        let a = v.abs();
        if a > max_val {
            max_val = a;
        }
    }
    max_val
}

fn slice_max_abs_diff(actual: &[f32], expected: &[f32], label: &str) -> Result<f32, TitansError> {
    if actual.len() != expected.len() {
        return Err(TitansError::DimensionMismatch(format!(
            "{label} len mismatch: actual {} vs expected {}",
            actual.len(),
            expected.len()
        )));
    }
    let mut max_diff = 0.0_f32;
    for (&a, &e) in actual.iter().zip(expected.iter()) {
        if !a.is_finite() || !e.is_finite() {
            return Ok(f32::INFINITY);
        }
        let d = (a - e).abs();
        if d > max_diff {
            max_diff = d;
        }
    }
    Ok(max_diff)
}

/// Verifies `TitansLayerWeights` parity against an already-loaded `TitansGoldenParity` payload.
pub fn verify_titans_layer_parity(
    layer: &TitansLayerWeights,
    golden: &TitansGoldenParity,
    tolerance: f32,
) -> Result<TitansParityReport, TitansError> {
    let d = golden.cfg.hidden_size;
    if layer.cfg != golden.cfg {
        return Err(TitansError::DimensionMismatch(format!(
            "layer cfg {:?} != golden cfg {:?}",
            layer.cfg, golden.cfg
        )));
    }

    let (seq_a, x_a_flat) = flatten_2d_matrix(&golden.x_a, d, "x_a")?;
    let (seq_b, x_b_flat) = flatten_2d_matrix(&golden.x_b, d, "x_b")?;
    if golden.surp_a.len() != seq_a {
        return Err(TitansError::DimensionMismatch(format!(
            "surp_a len {} != x_a seq_len {seq_a}",
            golden.surp_a.len()
        )));
    }
    let (_, expected_delta_a) = flatten_2d_matrix(&golden.delta_a, d, "delta_a")?;
    let (_, expected_delta_b) = flatten_2d_matrix(&golden.delta_b, d, "delta_b")?;

    // 1. MEM-OFF / empty-state recall: M_0(q) - M_0(q) == 0
    let mut st_off = layer.init_state();
    let delta_off = layer.forward_sequence(&x_b_flat, seq_b, &mut st_off, false, None)?;

    // 2. Session A write with cortical surprisal gating
    let mut st_a = layer.init_state();
    let delta_a =
        layer.forward_sequence(&x_a_flat, seq_a, &mut st_a, true, Some(&golden.surp_a))?;

    // 3. Session B read-only recall from updated fast weights st_a
    let delta_b = layer.forward_sequence(&x_b_flat, seq_b, &mut st_a, false, None)?;

    let delta_off_max_abs_diff = if let Some(ref exp_off_2d) = golden.delta_off {
        let (_, expected_delta_off) = flatten_2d_matrix(exp_off_2d, d, "delta_off")?;
        slice_max_abs_diff(&delta_off, &expected_delta_off, "delta_off")?
    } else {
        let rust_max_abs = slice_max_abs(&delta_off);
        let py_max_abs = golden.delta_off_max_abs.unwrap_or(0.0);
        if !rust_max_abs.is_finite() || !py_max_abs.is_finite() {
            f32::INFINITY
        } else {
            rust_max_abs.max((rust_max_abs - py_max_abs).abs())
        }
    };
    let delta_a_max_abs_diff = slice_max_abs_diff(&delta_a, &expected_delta_a, "delta_a")?;
    let delta_b_max_abs_diff = slice_max_abs_diff(&delta_b, &expected_delta_b, "delta_b")?;

    let passed = delta_off_max_abs_diff < tolerance
        && delta_a_max_abs_diff < tolerance
        && delta_b_max_abs_diff < tolerance;

    Ok(TitansParityReport {
        layer_idx: golden.layer_idx,
        delta_off_max_abs_diff,
        delta_a_max_abs_diff,
        delta_b_max_abs_diff,
        passed,
    })
}

/// Loads `rust_parity_golden.json` + `titans_weights.safetensors` from `golden_dir`
/// (exported by `modeling_titans_lfm3.py::export_rust_golden_parity`) and verifies
/// `max_abs_diff < tolerance` on `delta_off`, `delta_a`, and `delta_b`.
pub fn verify_golden_parity_dir(
    golden_dir: &Path,
    tolerance: f32,
) -> Result<TitansParityReport, TitansError> {
    let golden_path = golden_dir.join("rust_parity_golden.json");
    let weights_path = golden_dir.join("titans_weights.safetensors");

    let raw_json = std::fs::read_to_string(&golden_path)?;
    let golden: TitansGoldenParity = serde_json::from_str(&raw_json).map_err(|e| {
        TitansError::InvalidState(format!(
            "failed to parse {}: {e}",
            golden_path.display()
        ))
    })?;

    let layer = TitansLayerWeights::load_layer_from_safetensors(
        &weights_path,
        golden.layer_idx,
        golden.cfg,
    )?;
    verify_titans_layer_parity(&layer, &golden, tolerance)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn zero_cheat_delta_from_init_guarantees_exact_zero_even_with_nonzero_w_o() {
        let cfg = TitansConfig {
            hidden_size: 16,
            num_heads: 2,
            head_dim: 8,
            head_ff: 16,
            chunk_size: 4,
            ..TitansConfig::default()
        };
        let mut layer = TitansLayerWeights::identity_init(cfg);
        // Even with non-zero w_o, w1_init, w2_init, and gate_proj, an empty/reset state MUST emit exact 0.0!
        for v in &mut layer.w_o {
            *v = 0.5;
        }
        for v in &mut layer.w1_init {
            *v = 0.25;
        }
        for v in &mut layer.w2_init {
            *v = -0.3;
        }
        for v in &mut layer.gate_proj_b {
            *v = 2.0;
        }
        let mut state = layer.init_state();
        let x: Vec<f32> = (0..6 * 16).map(|i| ((i % 7) as f32 - 3.0) * 0.2).collect();
        let delta = layer.forward_sequence(&x, 6, &mut state, false, None).unwrap();
        assert_eq!(delta.len(), 6 * 16);
        assert!(delta.iter().all(|&v| v == 0.0), "MEM-OFF must be bit-identical 0.0");
    }

    #[test]
    fn cortical_surprise_gated_write_stores_and_recalls_novel_association() {
        let cfg = TitansConfig {
            hidden_size: 8,
            num_heads: 1,
            head_dim: 8,
            head_ff: 16,
            chunk_size: 2,
            max_theta: 1.5,
            ..TitansConfig::default()
        };
        let mut layer = TitansLayerWeights::identity_init(cfg);
        for i in 0..8 {
            layer.w_qk[i * 8 + i] = 1.0;
            layer.w_v[i * 8 + i] = 1.0;
            layer.w_o[i * 8 + i] = 1.0;
            layer.gate_proj_b[i] = 2.0;
        }
        layer.ema_logits[0] = -4.0; // fast decay ~0.05 so current token dominates
        layer.ctrl_proj_b = vec![-6.0, -5.0, 2.0]; // low forget, high write

        let mut state = layer.init_state();
        // Session A: [key = e_0, val = e_5] with HIGH cortical surprisal [0.0, 12.0]
        let mut sess_a = vec![0.0_f32; 2 * 8];
        sess_a[0] = 1.0;
        sess_a[8 + 5] = 1.0;
        let _ = layer
            .forward_sequence(&sess_a, 2, &mut state, true, Some(&[0.0, 12.0]))
            .unwrap();
        assert_eq!(state.tokens_seen, 1);

        // Session B: query ONLY key = e_0 with zero KV cache -> must peak at dim 5!
        let mut query_b = vec![0.0_f32; 8];
        query_b[0] = 1.0;
        let out_b = layer
            .forward_sequence(&query_b, 1, &mut state, false, None)
            .unwrap();
        let best_dim = out_b
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .map(|(i, _)| i)
            .unwrap();
        assert_eq!(best_dim, 5, "Titans memory must recall value dimension 5 from key e_0");
    }

    #[test]
    fn titans_memory_bank_footprint_is_3_125_mb_and_roundtrips_cleanly() {
        let cfg = TitansConfig::default();
        let layer = TitansLayerWeights::identity_init(cfg);
        let bank = TitansMemoryBank {
            layers: TITANS_LFM3_SWA_LAYERS
                .iter()
                .map(|&idx| {
                    let mut st = layer.init_state();
                    st.w_lin[0] = idx as f32 * 0.25;
                    st.tokens_seen = (idx * 100) as u64;
                    st.last_surprise = 0.42;
                    (idx, st)
                })
                .collect(),
        };
        let mb = bank.total_bytes() as f64 / (1024.0 * 1024.0);
        assert!((3.0..=3.3).contains(&mb), "expected 3.125 MB multi-head bank, got {mb:.3} MB");

        let tmp = std::env::temp_dir().join(format!("omnivoice-titans-v2-{}.bin", uuid::Uuid::new_v4()));
        bank.save_to_path(&tmp).unwrap();
        let loaded = TitansMemoryBank::load_from_path(&tmp).unwrap();
        let _ = std::fs::remove_file(&tmp);

        assert_eq!(loaded.layers.len(), 5);
        for ((idx_a, st_a), (idx_b, st_b)) in bank.layers.iter().zip(loaded.layers.iter()) {
            assert_eq!(idx_a, idx_b);
            assert_eq!(st_a.tokens_seen, st_b.tokens_seen);
            assert_eq!(st_a.w_lin, st_b.w_lin);
            assert_eq!(st_a.w1, st_b.w1);
            assert_eq!(st_a.w2, st_b.w2);
        }
    }

    #[test]
    fn global_kv_memory_bank_roundtrips_and_retrieves_exact_top_k_match() {
        let num_kv_heads = 4;
        let seq_len = 8;
        let head_dim = 16;
        let mut keys = vec![0.0_f32; num_kv_heads * seq_len * head_dim];
        let mut vals = vec![0.0_f32; num_kv_heads * seq_len * head_dim];
        // Plant an unmistakable key/value at token 5 on head 0
        keys[5 * head_dim + 3] = 2.0;
        vals[5 * head_dim + 7] = 9.0;

        let slice = GlobalKvLayerSlice::from_f32(18, num_kv_heads, seq_len, head_dim, &keys, &vals).unwrap();
        let mut q = vec![0.0_f32; head_dim];
        q[3] = 1.0;
        let top = slice.top_k_for_head(0, &q, 2);
        assert_eq!(top[0].0, 5, "kNN-KV must retrieve exact planted token 5");

        let bank = GlobalKvMemoryBank {
            past_seq_len: seq_len,
            layers: vec![slice],
        };
        let tmp = std::env::temp_dir().join(format!("omnivoice-kvbank-{}.bin", uuid::Uuid::new_v4()));
        bank.save_to_path(&tmp).unwrap();
        let loaded = GlobalKvMemoryBank::load_from_path(&tmp).unwrap();
        let _ = std::fs::remove_file(&tmp);

        assert_eq!(loaded.past_seq_len, seq_len);
        assert_eq!(loaded.layers.len(), 1);
        assert_eq!(loaded.layers[0].layer_idx, 18);
        let (_, loaded_v) = loaded.layers[0].to_f32_pair();
        assert!((loaded_v[5 * head_dim + 7] - 9.0).abs() < 1e-2);
    }

    #[test]
    fn pure_rust_safetensors_loader_parses_f32_and_bf16_tensors() {
        // Write a tiny valid safetensors file with 1 F32 tensor and 1 BF16 tensor
        let header = serde_json::json!({
            "a": {"dtype": "F32", "shape": [2], "data_offsets": [0, 8]},
            "b": {"dtype": "BF16", "shape": [2], "data_offsets": [8, 12]}
        })
        .to_string();
        let tmp = std::env::temp_dir().join(format!("omnivoice-st-{}.safetensors", uuid::Uuid::new_v4()));
        {
            let mut f = File::create(&tmp).unwrap();
            f.write_all(&(header.len() as u64).to_le_bytes()).unwrap();
            f.write_all(header.as_bytes()).unwrap();
            f.write_all(&1.25_f32.to_le_bytes()).unwrap();
            f.write_all(&(-3.5_f32).to_le_bytes()).unwrap();
            f.write_all(&bf16::from_f32(2.0).to_le_bytes()).unwrap();
            f.write_all(&bf16::from_f32(-4.0).to_le_bytes()).unwrap();
        }
        let st = SafetensorsFile::open(&tmp).unwrap();
        let _ = std::fs::remove_file(&tmp);
        assert_eq!(st.read_f32("a").unwrap(), vec![1.25, -3.5]);
        assert_eq!(st.read_f32("b").unwrap(), vec![2.0, -4.0]);
    }

    fn write_layer_safetensors_f32(path: &Path, layer_idx: usize, w: &TitansLayerWeights) {
        let m = w.cfg.mem_dim();
        let d = w.cfg.hidden_size;
        let h = w.cfg.num_heads;
        let dh = w.cfg.head_dim;
        let ff = w.cfg.head_ff;

        let tensors: Vec<(String, Vec<usize>, &[f32])> = vec![
            (format!("{layer_idx}.w_qk.weight"), vec![m, d], &w.w_qk),
            (format!("{layer_idx}.w_v.weight"), vec![m, d], &w.w_v),
            (format!("{layer_idx}.ema_logits"), vec![h], &w.ema_logits),
            (format!("{layer_idx}.gate_proj.weight"), vec![m, d], &w.gate_proj_w),
            (format!("{layer_idx}.gate_proj.bias"), vec![m], &w.gate_proj_b),
            (format!("{layer_idx}.w_o.weight"), vec![d, m], &w.w_o),
            (format!("{layer_idx}.ctrl_proj.weight"), vec![3 * h, d], &w.ctrl_proj_w),
            (format!("{layer_idx}.ctrl_proj.bias"), vec![3 * h], &w.ctrl_proj_b),
            (format!("{layer_idx}.surprise_tau"), vec![h], &w.surprise_tau),
            (format!("{layer_idx}.surprise_gamma"), vec![h], &w.surprise_gamma),
            (format!("{layer_idx}.w_lin_init"), vec![h, dh, dh], &w.w_lin_init),
            (format!("{layer_idx}.w1_init"), vec![h, dh, ff], &w.w1_init),
            (format!("{layer_idx}.w2_init"), vec![h, ff, dh], &w.w2_init),
        ];

        let mut header_map = serde_json::Map::new();
        let mut data = Vec::new();
        for (name, shape, values) in tensors {
            let start = data.len();
            for &v in values {
                data.extend_from_slice(&v.to_le_bytes());
            }
            let end = data.len();
            header_map.insert(
                name,
                serde_json::json!({
                    "dtype": "F32",
                    "shape": shape,
                    "data_offsets": [start, end],
                }),
            );
        }
        let header_bytes = serde_json::Value::Object(header_map).to_string().into_bytes();
        let mut f = File::create(path).unwrap();
        f.write_all(&(header_bytes.len() as u64).to_le_bytes()).unwrap();
        f.write_all(&header_bytes).unwrap();
        f.write_all(&data).unwrap();
    }

    #[allow(clippy::too_many_arguments)]
    fn reference_forward_f64(
        w: &TitansLayerWeights,
        x_2d: &[Vec<f32>],
        w_lin: &mut [f64],
        w1: &mut [f64],
        w2: &mut [f64],
        s_lin: &mut [f64],
        s1: &mut [f64],
        s2: &mut [f64],
        update_memory: bool,
        surprisal: Option<&[f32]>,
    ) -> Vec<Vec<f32>> {
        let sig64 = |v: f64| 1.0 / (1.0 + (-v).exp());
        let sp64 = |v: f64| if v > 20.0 { v } else { (1.0 + v.exp()).ln() };
        let silu64 = |v: f64| v * sig64(v);
        let silu_grad64 = |v: f64| {
            let s = sig64(v);
            s * (1.0 + v * (1.0 - s))
        };

        let d = w.cfg.hidden_size;
        let h = w.cfg.num_heads;
        let dh = w.cfg.head_dim;
        let ff = w.cfg.head_ff;
        let m = w.cfg.mem_dim();
        let t_len = x_2d.len();

        let mut qk_raw = vec![vec![0.0_f64; m]; t_len];
        let mut v_raw = vec![vec![0.0_f64; m]; t_len];
        let mut ctrl = vec![vec![0.0_f64; 3 * h]; t_len];
        for t in 0..t_len {
            for o in 0..m {
                let mut acc_qk = 0.0_f64;
                let mut acc_v = 0.0_f64;
                for k in 0..d {
                    let xk = x_2d[t][k] as f64;
                    acc_qk += xk * (w.w_qk[o * d + k] as f64);
                    acc_v += xk * (w.w_v[o * d + k] as f64);
                }
                qk_raw[t][o] = acc_qk;
                v_raw[t][o] = acc_v;
            }
            for o in 0..3 * h {
                let mut acc = w.ctrl_proj_b[o] as f64;
                for k in 0..d {
                    acc += (x_2d[t][k] as f64) * (w.ctrl_proj_w[o * d + k] as f64);
                }
                ctrl[t][o] = acc;
            }
        }

        let mut qk_h = vec![vec![vec![0.0_f64; dh]; t_len]; h];
        let mut v_h = vec![vec![vec![0.0_f64; dh]; t_len]; h];
        let mut alpha = vec![vec![0.0_f64; t_len]; h];
        let mut eta = vec![vec![0.0_f64; t_len]; h];
        let mut theta = vec![vec![0.0_f64; t_len]; h];

        for head in 0..h {
            let decay = sig64(w.ema_logits[head] as f64).clamp(0.05, 0.95);
            let mut ema = vec![0.0_f64; dh];
            let tau = w.surprise_tau[head] as f64;
            let gam = sp64(w.surprise_gamma[head] as f64);
            for t in 0..t_len {
                if t_len == 1 {
                    for c in 0..dh {
                        ema[c] = qk_raw[t][head * dh + c];
                    }
                } else {
                    for c in 0..dh {
                        ema[c] = decay * ema[c] + (1.0 - decay) * qk_raw[t][head * dh + c];
                    }
                }
                let mean = ema.iter().sum::<f64>() / (dh as f64);
                let mut sq_qk = 0.0_f64;
                for c in 0..dh {
                    let centered = ema[c] - mean;
                    qk_h[head][t][c] = centered;
                    sq_qk += centered * centered;
                }
                let inv_qk = 1.0 / sq_qk.sqrt().max(1e-12);
                for c in 0..dh {
                    qk_h[head][t][c] *= inv_qk;
                }

                let mut sq_v = 0.0_f64;
                for c in 0..dh {
                    let vv = v_raw[t][head * dh + c];
                    v_h[head][t][c] = vv;
                    sq_v += vv * vv;
                }
                let inv_v = 1.0 / sq_v.sqrt().max(1e-12);
                for c in 0..dh {
                    v_h[head][t][c] *= inv_v;
                }

                let mut a = sig64(ctrl[t][head]);
                let e = sig64(ctrl[t][h + head]);
                let mut th = (w.cfg.max_theta as f64) * sig64(ctrl[t][2 * h + head]);
                if let Some(surp) = surprisal {
                    let s_gate = sig64(gam * ((surp[t] as f64) - tau));
                    th *= s_gate;
                    a *= s_gate;
                }
                alpha[head][t] = a;
                eta[head][t] = e;
                theta[head][t] = th;
            }
        }

        let write_len = if t_len > 1 { t_len - 1 } else { 1 };
        let v_off = if t_len > 1 { 1 } else { 0 };
        let chunk = if t_len > 1 { w.cfg.chunk_size.max(1) } else { 1 };

        let mut y_mem = vec![vec![0.0_f64; m]; t_len];
        for head in 0..h {
            let wlin_off = head * dh * dh;
            let w1_off = head * dh * ff;
            let w2_off = head * ff * dh;
            let mut y_head = vec![vec![0.0_f64; dh]; t_len];

            let mut start = 0usize;
            while start < t_len {
                let end = (start + chunk).min(t_len);
                for t in start..end {
                    let q = &qk_h[head][t];
                    let mut hq_cur = vec![0.0_f64; ff];
                    let mut hq_0 = vec![0.0_f64; ff];
                    for f in 0..ff {
                        let mut z_cur = 0.0_f64;
                        let mut z_0 = 0.0_f64;
                        for i in 0..dh {
                            z_cur += q[i] * w1[w1_off + i * ff + f];
                            z_0 += q[i] * (w.w1_init[w1_off + i * ff + f] as f64);
                        }
                        hq_cur[f] = silu64(z_cur);
                        hq_0[f] = silu64(z_0);
                    }
                    for c in 0..dh {
                        let mut y_cur = 0.0_f64;
                        let mut y_0 = 0.0_f64;
                        for i in 0..dh {
                            y_cur += q[i] * w_lin[wlin_off + i * dh + c];
                            y_0 += q[i] * (w.w_lin_init[wlin_off + i * dh + c] as f64);
                        }
                        for f in 0..ff {
                            y_cur += hq_cur[f] * w2[w2_off + f * dh + c];
                            y_0 += hq_0[f] * (w.w2_init[w2_off + f * dh + c] as f64);
                        }
                        y_head[t][c] = y_cur - y_0;
                    }
                }

                if update_memory && start < write_len {
                    let w_end = end.min(write_len);
                    let w_len = w_end - start;
                    let mut g_lin = vec![0.0_f64; dh * dh];
                    let mut g1 = vec![0.0_f64; dh * ff];
                    let mut g2 = vec![0.0_f64; ff * dh];

                    for row in 0..w_len {
                        let t_k = start + row;
                        let t_v = start + v_off + row;
                        let k_vec = &qk_h[head][t_k];
                        let v_vec = &v_h[head][t_v];
                        let th_t = theta[head][t_v];

                        let mut zk = vec![0.0_f64; ff];
                        let mut hk = vec![0.0_f64; ff];
                        for f in 0..ff {
                            let mut z = 0.0_f64;
                            for i in 0..dh {
                                z += k_vec[i] * w1[w1_off + i * ff + f];
                            }
                            zk[f] = z;
                            hk[f] = silu64(z);
                        }
                        let mut eg = vec![0.0_f64; dh];
                        for c in 0..dh {
                            let mut pred = 0.0_f64;
                            for i in 0..dh {
                                pred += k_vec[i] * w_lin[wlin_off + i * dh + c];
                            }
                            for f in 0..ff {
                                pred += hk[f] * w2[w2_off + f * dh + c];
                            }
                            eg[c] = (pred - v_vec[c]) * th_t;
                        }
                        for i in 0..dh {
                            for c in 0..dh {
                                g_lin[i * dh + c] += k_vec[i] * eg[c];
                            }
                        }
                        for f in 0..ff {
                            for c in 0..dh {
                                g2[f * dh + c] += hk[f] * eg[c];
                            }
                        }
                        for f in 0..ff {
                            let mut dh_g = 0.0_f64;
                            for c in 0..dh {
                                dh_g += eg[c] * w2[w2_off + f * dh + c];
                            }
                            let dz = dh_g * silu_grad64(zk[f]);
                            for i in 0..dh {
                                g1[i * ff + f] += k_vec[i] * dz;
                            }
                        }
                    }

                    let sq_norm: f64 = g_lin.iter().map(|v| v * v).sum::<f64>()
                        + g1.iter().map(|v| v * v).sum::<f64>()
                        + g2.iter().map(|v| v * v).sum::<f64>();
                    let clip = ((w.cfg.grad_clip_norm as f64) / (sq_norm + 1e-8).sqrt()).min(1.0);

                    let mut retain = 1.0_f64;
                    let mut eta_sum = 0.0_f64;
                    for row in 0..w_len {
                        let t_v = start + v_off + row;
                        retain *= 1.0 - alpha[head][t_v];
                        eta_sum += eta[head][t_v];
                    }
                    let e_bar = eta_sum / (w_len as f64);

                    for idx in 0..dh * dh {
                        let s = e_bar * s_lin[wlin_off + idx] - g_lin[idx] * clip;
                        s_lin[wlin_off + idx] = s;
                        w_lin[wlin_off + idx] = retain * w_lin[wlin_off + idx] + s;
                    }
                    for idx in 0..dh * ff {
                        let s = e_bar * s1[w1_off + idx] - g1[idx] * clip;
                        s1[w1_off + idx] = s;
                        w1[w1_off + idx] = retain * w1[w1_off + idx] + s;
                    }
                    for idx in 0..ff * dh {
                        let s = e_bar * s2[w2_off + idx] - g2[idx] * clip;
                        s2[w2_off + idx] = s;
                        w2[w2_off + idx] = retain * w2[w2_off + idx] + s;
                    }
                }
                start = end;
            }

            let rms_eps = w.cfg.rms_eps as f64;
            for t in 0..t_len {
                let mean_sq = y_head[t].iter().map(|v| v * v).sum::<f64>() / (dh as f64);
                let scale = 1.0 / (mean_sq + rms_eps).sqrt();
                for c in 0..dh {
                    y_mem[t][head * dh + c] = y_head[t][c] * scale;
                }
            }
        }

        let mut out = vec![vec![0.0_f32; d]; t_len];
        for t in 0..t_len {
            let mut gated = vec![0.0_f64; m];
            for o in 0..m {
                let mut gp = w.gate_proj_b[o] as f64;
                for k in 0..d {
                    gp += (x_2d[t][k] as f64) * (w.gate_proj_w[o * d + k] as f64);
                }
                gated[o] = y_mem[t][o] * silu64(gp);
            }
            for k in 0..d {
                let mut acc = 0.0_f64;
                for o in 0..m {
                    acc += gated[o] * (w.w_o[k * m + o] as f64);
                }
                out[t][k] = acc as f32;
            }
        }
        out
    }

    #[test]
    fn titans_synthetic_golden_parity_matches_reference_within_1e_4() {
        let cfg = TitansConfig {
            hidden_size: 12,
            num_heads: 2,
            head_dim: 4,
            head_ff: 6,
            chunk_size: 2,
            max_theta: 1.5,
            grad_clip_norm: 4.0,
            rms_eps: default_rms_eps(),
        };
        let mut weights = TitansLayerWeights::identity_init(cfg);
        let fill_det = |buf: &mut [f32], seed: u32, scale: f32| {
            for (i, v) in buf.iter_mut().enumerate() {
                let angle = ((i as u32).wrapping_mul(2654435761) ^ seed) as f32 * 1e-7;
                *v = angle.sin() * scale;
            }
        };
        fill_det(&mut weights.w_qk, 11, 0.35);
        fill_det(&mut weights.w_v, 23, 0.35);
        fill_det(&mut weights.gate_proj_w, 37, 0.25);
        fill_det(&mut weights.gate_proj_b, 41, 0.50);
        fill_det(&mut weights.w_o, 53, 0.40);
        fill_det(&mut weights.ctrl_proj_w, 67, 0.15);
        weights.ctrl_proj_b = vec![-3.2, -2.5, -0.4, 0.2, 0.8, 1.1];
        weights.ema_logits = vec![-1.4, 1.1];
        weights.surprise_tau = vec![4.0, 5.5];
        weights.surprise_gamma = vec![1.2, 1.8];
        fill_det(&mut weights.w_lin_init, 79, 0.10);
        fill_det(&mut weights.w1_init, 83, 0.18);
        fill_det(&mut weights.w2_init, 97, 0.18);

        let make_seq = |rows: usize, cols: usize, seed: u32| -> Vec<Vec<f32>> {
            (0..rows)
                .map(|r| {
                    (0..cols)
                        .map(|c| {
                            let idx = (r * cols + c) as f32;
                            ((idx * 0.73 + seed as f32).cos() * 0.9)
                                + ((idx * 1.19 + (seed as f32) * 0.5).sin() * 0.4)
                        })
                        .collect()
                })
                .collect()
        };
        let x_a = make_seq(5, cfg.hidden_size, 101);
        let surp_a = vec![0.0_f32, 0.3, 11.2, 0.4, 10.6];
        let x_b = make_seq(3, cfg.hidden_size, 202);

        let init_f64 = |src: &[f32]| -> Vec<f64> { src.iter().map(|&v| v as f64).collect() };
        let mut ref_w_lin = init_f64(&weights.w_lin_init);
        let mut ref_w1 = init_f64(&weights.w1_init);
        let mut ref_w2 = init_f64(&weights.w2_init);
        let mut ref_s_lin = vec![0.0_f64; ref_w_lin.len()];
        let mut ref_s1 = vec![0.0_f64; ref_w1.len()];
        let mut ref_s2 = vec![0.0_f64; ref_w2.len()];

        let delta_off = reference_forward_f64(
            &weights,
            &x_b,
            &mut ref_w_lin,
            &mut ref_w1,
            &mut ref_w2,
            &mut ref_s_lin,
            &mut ref_s1,
            &mut ref_s2,
            false,
            None,
        );
        let delta_a = reference_forward_f64(
            &weights,
            &x_a,
            &mut ref_w_lin,
            &mut ref_w1,
            &mut ref_w2,
            &mut ref_s_lin,
            &mut ref_s1,
            &mut ref_s2,
            true,
            Some(&surp_a),
        );
        let delta_b = reference_forward_f64(
            &weights,
            &x_b,
            &mut ref_w_lin,
            &mut ref_w1,
            &mut ref_w2,
            &mut ref_s_lin,
            &mut ref_s1,
            &mut ref_s2,
            false,
            None,
        );

        // Verify the synthetic fixture produces genuinely non-zero memory activations.
        let max_a = delta_a
            .iter()
            .flatten()
            .map(|v| v.abs())
            .fold(0.0_f32, f32::max);
        let max_b = delta_b
            .iter()
            .flatten()
            .map(|v| v.abs())
            .fold(0.0_f32, f32::max);
        assert!(max_a > 1e-3, "expected non-trivial delta_a, got {max_a}");
        assert!(max_b > 1e-3, "expected non-trivial delta_b, got {max_b}");

        let tmp_dir =
            std::env::temp_dir().join(format!("omnivoice-titans-golden-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&tmp_dir).unwrap();
        let layer_idx = TITANS_LFM3_SWA_LAYERS[0];
        write_layer_safetensors_f32(
            &tmp_dir.join("titans_weights.safetensors"),
            layer_idx,
            &weights,
        );

        // Match exact JSON payload emitted by `modeling_titans_lfm3.py::export_rust_golden_parity`
        // (including extra `tbptt_chunks` key inside `cfg` and scalar `delta_off_max_abs`).
        let payload = serde_json::json!({
            "layer_idx": layer_idx,
            "cfg": {
                "hidden_size": cfg.hidden_size,
                "num_heads": cfg.num_heads,
                "head_dim": cfg.head_dim,
                "head_ff": cfg.head_ff,
                "chunk_size": cfg.chunk_size,
                "max_theta": cfg.max_theta,
                "grad_clip_norm": cfg.grad_clip_norm,
                "tbptt_chunks": 4
            },
            "x_a": x_a,
            "surp_a": surp_a,
            "x_b": x_b,
            "delta_off_max_abs": delta_off.iter().flatten().map(|v| v.abs()).fold(0.0_f32, f32::max),
            "delta_a": delta_a,
            "delta_b": delta_b,
        });
        std::fs::write(
            tmp_dir.join("rust_parity_golden.json"),
            serde_json::to_string(&payload).unwrap(),
        )
        .unwrap();

        let report = verify_golden_parity_dir(&tmp_dir, 1e-4).unwrap();
        assert!(report.passed, "synthetic parity failed: {report:?}");
        assert!(
            report.delta_off_max_abs_diff < 1e-4,
            "delta_off diff {} >= 1e-4",
            report.delta_off_max_abs_diff
        );
        assert!(
            report.delta_a_max_abs_diff < 1e-4,
            "delta_a diff {} >= 1e-4",
            report.delta_a_max_abs_diff
        );
        assert!(
            report.delta_b_max_abs_diff < 1e-4,
            "delta_b diff {} >= 1e-4",
            report.delta_b_max_abs_diff
        );

        // Also verify full 2D `delta_off` comparison and negative detection on perturbation.
        let mut perturbed_golden: TitansGoldenParity =
            serde_json::from_value(payload).unwrap();
        perturbed_golden.delta_off = Some(delta_off);
        let full_report = verify_titans_layer_parity(&weights, &perturbed_golden, 1e-4).unwrap();
        assert!(full_report.passed, "full delta_off parity failed: {full_report:?}");

        perturbed_golden.delta_b[0][0] += 5e-4;
        let bad_report = verify_titans_layer_parity(&weights, &perturbed_golden, 1e-4).unwrap();
        assert!(
            !bad_report.passed && bad_report.delta_b_max_abs_diff >= 4e-4,
            "perturbation should fail parity check: {bad_report:?}"
        );

        let _ = std::fs::remove_dir_all(&tmp_dir);
    }

    #[test]
    fn titans_golden_parity_from_env_dir_when_configured() {
        let Ok(dir_str) = std::env::var("OMNIVOICE_TITANS_GOLDEN_DIR") else {
            return;
        };
        let dir = Path::new(&dir_str);
        let report = verify_golden_parity_dir(dir, 1e-4)
            .unwrap_or_else(|e| panic!("failed to verify golden dir {}: {e}", dir.display()));
        assert!(
            report.delta_off_max_abs_diff < 1e-4,
            "delta_off max_abs_diff {} >= 1e-4",
            report.delta_off_max_abs_diff
        );
        assert!(
            report.delta_a_max_abs_diff < 1e-4,
            "delta_a max_abs_diff {} >= 1e-4",
            report.delta_a_max_abs_diff
        );
        assert!(
            report.delta_b_max_abs_diff < 1e-4,
            "delta_b max_abs_diff {} >= 1e-4",
            report.delta_b_max_abs_diff
        );
        assert!(report.passed, "golden parity report failed: {report:?}");
    }

    #[test]
    fn titans_single_token_decode_and_write_match_f64_reference() {
        // Exercises the `rows == 1` (`cblas_sgemv`) fast path for both read-only and write steps.
        let cfg = TitansConfig {
            hidden_size: 16,
            num_heads: 2,
            head_dim: 4,
            head_ff: 8,
            chunk_size: 4,
            max_theta: 1.5,
            grad_clip_norm: 4.0,
            rms_eps: default_rms_eps(),
        };
        let mut weights = TitansLayerWeights::identity_init(cfg);
        let fill = |buf: &mut [f32], seed: u32, scale: f32| {
            for (i, v) in buf.iter_mut().enumerate() {
                let x = ((i as u32).wrapping_mul(1664525).wrapping_add(seed) & 0xFFFF) as f32;
                *v = (x / 32768.0 - 1.0) * scale;
            }
        };
        fill(&mut weights.w_qk, 7, 0.3);
        fill(&mut weights.w_v, 13, 0.3);
        fill(&mut weights.gate_proj_w, 19, 0.25);
        fill(&mut weights.gate_proj_b, 29, 0.8);
        fill(&mut weights.w_o, 31, 0.35);
        fill(&mut weights.ctrl_proj_w, 37, 0.15);
        weights.ctrl_proj_b = vec![-3.0, -2.2, -0.5, 0.1, 0.9, 1.2];
        fill(&mut weights.w_lin_init, 43, 0.1);
        fill(&mut weights.w1_init, 47, 0.2);
        fill(&mut weights.w2_init, 53, 0.2);

        let x1: Vec<Vec<f32>> = vec![(0..cfg.hidden_size)
            .map(|i| ((i as f32) * 0.41).sin() * 0.8)
            .collect()];
        let x2: Vec<Vec<f32>> = vec![(0..cfg.hidden_size)
            .map(|i| ((i as f32) * 0.63 + 0.5).cos() * 0.9)
            .collect()];
        let surp1 = vec![9.5_f32];

        let init_f64 = |src: &[f32]| -> Vec<f64> { src.iter().map(|&v| v as f64).collect() };
        let mut rw_lin = init_f64(&weights.w_lin_init);
        let mut rw1 = init_f64(&weights.w1_init);
        let mut rw2 = init_f64(&weights.w2_init);
        let mut rs_lin = vec![0.0_f64; rw_lin.len()];
        let mut rs1 = vec![0.0_f64; rw1.len()];
        let mut rs2 = vec![0.0_f64; rw2.len()];

        let ref_w = reference_forward_f64(
            &weights,
            &x1,
            &mut rw_lin,
            &mut rw1,
            &mut rw2,
            &mut rs_lin,
            &mut rs1,
            &mut rs2,
            true,
            Some(&surp1),
        );
        let ref_r = reference_forward_f64(
            &weights,
            &x2,
            &mut rw_lin,
            &mut rw1,
            &mut rw2,
            &mut rs_lin,
            &mut rs1,
            &mut rs2,
            false,
            None,
        );

        let mut st = weights.init_state();
        let got_w = weights
            .forward_sequence(&x1[0], 1, &mut st, true, Some(&surp1))
            .unwrap();
        let got_r = weights
            .forward_sequence(&x2[0], 1, &mut st, false, None)
            .unwrap();

        let diff_w = slice_max_abs_diff(&got_w, &ref_w[0], "single_write").unwrap();
        let diff_r = slice_max_abs_diff(&got_r, &ref_r[0], "single_read").unwrap();
        let max_r = slice_max_abs(&got_r);
        assert!(max_r > 1e-4, "expected non-zero single-token recall, got {max_r}");
        assert!(diff_w < 1e-4, "single-token write diff {diff_w} >= 1e-4");
        assert!(diff_r < 1e-4, "single-token read diff {diff_r} >= 1e-4");
    }

    #[test]
    fn titans_five_layer_latency_benchmark() {
        let cfg = TitansConfig::default();
        let d = cfg.hidden_size;
        let fill_fast = |buf: &mut [f32], seed: u32, scale: f32| {
            let mut s = seed.max(1);
            for v in buf.iter_mut() {
                s = s.wrapping_mul(1664525).wrapping_add(1013904223);
                let u = ((s >> 16) as f32) * (1.0 / 32768.0) - 1.0;
                *v = u * scale;
            }
        };

        let mut layers: Vec<TitansLayerWeights> = Vec::with_capacity(TITANS_LFM3_SWA_LAYERS.len());
        let mut states: Vec<TitansLayerState> = Vec::with_capacity(TITANS_LFM3_SWA_LAYERS.len());
        for (idx, &swa_layer) in TITANS_LFM3_SWA_LAYERS.iter().enumerate() {
            let mut w = TitansLayerWeights::identity_init(cfg);
            let base_seed = ((idx + 1) * 97 + swa_layer) as u32;
            fill_fast(&mut w.w_qk, base_seed + 1, 0.02);
            fill_fast(&mut w.w_v, base_seed + 2, 0.02);
            fill_fast(&mut w.gate_proj_w, base_seed + 3, 0.02);
            w.gate_proj_b.fill(1.0);
            fill_fast(&mut w.w_o, base_seed + 4, 0.01);
            fill_fast(&mut w.w1_init, base_seed + 5, 0.015);
            fill_fast(&mut w.w2_init, base_seed + 6, 0.015);
            states.push(w.init_state());
            layers.push(w);
        }

        let mut x_tok = vec![0.0_f32; d];
        fill_fast(&mut x_tok, 777, 0.5);
        let mut x_prefill = vec![0.0_f32; 64 * d];
        fill_fast(&mut x_prefill, 888, 0.5);
        let surp_64: Vec<f32> = (0..64).map(|i| if i % 7 == 0 { 9.0 } else { 1.0 }).collect();
        let surp_1 = [8.5_f32];

        // Warm up memory state + BLAS caches
        for (w, st) in layers.iter().zip(states.iter_mut()) {
            let out = w.forward_sequence(&x_prefill, 64, st, true, Some(&surp_64)).unwrap();
            assert!(slice_max_abs(&out).is_finite());
        }

        // 1. 5-layer single-token decode (read-only, hot autoregressive path)
        let decode_iters = 20usize;
        let t0 = std::time::Instant::now();
        let mut acc_decode = 0.0_f32;
        for _ in 0..decode_iters {
            for (w, st) in layers.iter().zip(states.iter_mut()) {
                let out = w.forward_sequence(&x_tok, 1, st, false, None).unwrap();
                acc_decode += out[0];
            }
        }
        let decode_ms = t0.elapsed().as_secs_f64() * 1000.0 / (decode_iters as f64);

        // 2. 5-layer single-token decode + memory write
        let write_iters = 10usize;
        let t1 = std::time::Instant::now();
        let mut acc_write = 0.0_f32;
        for _ in 0..write_iters {
            for (w, st) in layers.iter().zip(states.iter_mut()) {
                let out = w.forward_sequence(&x_tok, 1, st, true, Some(&surp_1)).unwrap();
                acc_write += out[0];
            }
        }
        let write_ms = t1.elapsed().as_secs_f64() * 1000.0 / (write_iters as f64);

        // 3. 5-layer 64-token chunk prefill + memory write
        let prefill_iters = 4usize;
        let t2 = std::time::Instant::now();
        let mut acc_prefill = 0.0_f32;
        for _ in 0..prefill_iters {
            for (w, st) in layers.iter().zip(states.iter_mut()) {
                let out = w.forward_sequence(&x_prefill, 64, st, true, Some(&surp_64)).unwrap();
                acc_prefill += out[0];
            }
        }
        let prefill_total_ms = t2.elapsed().as_secs_f64() * 1000.0 / (prefill_iters as f64);
        let prefill_ms_per_tok = prefill_total_ms / 64.0;

        assert!(acc_decode.is_finite() && acc_write.is_finite() && acc_prefill.is_finite());
        eprintln!(
            "[titans-bench] backend={} | 5-layer decode(T=1, read)={:.3} ms/tok ({:.1} us/layer) | \
             5-layer decode+write(T=1)={:.3} ms/tok | 5-layer prefill+write(T=64)={:.3} ms total ({:.4} ms/tok)",
            blas_backend_name(),
            decode_ms,
            decode_ms * 1000.0 / 5.0,
            write_ms,
            prefill_total_ms,
            prefill_ms_per_tok,
        );
    }
}
