pub use reqwest;

pub mod cleanup;
pub mod grammar;
pub mod lfm3_audio;
pub mod llm;
pub mod local_llm;
pub mod models;
pub mod omni_router;
pub mod security;
pub mod self_correction;
pub mod store;
pub mod titans_lmm;

/// Generates a 128-bit random lowercase hex string (using UUID v4 CSPRNG) for session tokens.
pub fn uuid_hex_token() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}
