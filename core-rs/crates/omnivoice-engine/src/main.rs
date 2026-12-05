use std::path::PathBuf;
use std::sync::Arc;

use omnivoice_core::store::RuntimeStore;
use omnivoice_engine::{build_router, AppState};
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() {
    let env_filter = EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| EnvFilter::new("info,ort::logging=warn,ort=warn"));
    tracing_subscriber::fmt()
        .with_env_filter(env_filter)
        .init();

    let port: u16 = std::env::var("OMNIVOICE_ENGINE_PORT")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(8765);

    let data_dir = std::env::var("OMNIVOICE_ENGINE_DATA_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("./engine-data"));
    let db_path = data_dir.join("omnivoice.db");
    let model_root = std::env::var_os("OMNIVOICE_MODEL_ROOT")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);

    let store = RuntimeStore::open(&db_path).expect("failed to open RuntimeStore SQLite DB");
    let auth_token = std::env::var("OMNIVOICE_ENGINE_TOKEN").ok();
    if let Some(ref token) = auth_token {
        let trimmed = token.trim();
        if !trimmed.is_empty() {
            let _ = std::fs::create_dir_all(&data_dir);
            let token_path = data_dir.join("engine-token");
            if std::fs::write(&token_path, format!("{trimmed}\n")).is_ok() {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    let _ = std::fs::set_permissions(&token_path, std::fs::Permissions::from_mode(0o600));
                }
            }
        }
    }
    let kv_memory_path = data_dir.join("ember_kv_memory.bin");
    let state = Arc::new(AppState::with_paths(
        store,
        auth_token,
        model_root,
        Some(kv_memory_path),
    ));
    let idle_state = state.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_secs(60));
        loop {
            interval.tick().await;
            if idle_state.lfm3_audio.maybe_unload_if_idle() {
                tracing::info!("Unloaded idle LFM3-Audio-2B ONNX sessions after 15m inactivity");
            }
        }
    });
    let app = build_router(state);

    let addr = format!("127.0.0.1:{port}");
    let listener = TcpListener::bind(&addr)
        .await
        .unwrap_or_else(|err| panic!("failed to bind {addr}: {err}"));
    tracing::info!("omnivoice-engine (Rust) listening on http://{addr}");
    axum::serve(listener, app).await.expect("server error");
}
