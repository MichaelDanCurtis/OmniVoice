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
    let _ = std::fs::create_dir_all(&data_dir);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&data_dir, std::fs::Permissions::from_mode(0o700));
    }
    let db_path = data_dir.join("omnivoice.db");
    let model_root = std::env::var_os("OMNIVOICE_MODEL_ROOT")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);

    let store = match RuntimeStore::open(&db_path) {
        Ok(store) => store,
        Err(err) => {
            tracing::error!("failed to open RuntimeStore SQLite DB at {}: {err}", db_path.display());
            std::process::exit(1);
        }
    };
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&db_path, std::fs::Permissions::from_mode(0o600));
    }
    // Fail-closed auth: always require a session token even if launched directly without env var.
    let auth_token = std::env::var("OMNIVOICE_ENGINE_TOKEN")
        .ok()
        .map(|t| t.trim().to_string())
        .filter(|t| !t.is_empty())
        .or_else(|| {
            Some(format!(
                "{}{}",
                omnivoice_core::uuid_hex_token(),
                omnivoice_core::uuid_hex_token()
            ))
        });
    if let Some(ref token) = auth_token {
        let token_path = data_dir.join("engine-token");
        write_private_file(&token_path, format!("{token}\n").as_bytes());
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
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let llama_idle = std::time::Duration::from_secs(15 * 60);
        loop {
            interval.tick().await;
            let s = idle_state.clone();
            let _ = tokio::task::spawn_blocking(move || {
                if s.lfm3_audio.maybe_unload_if_idle() {
                    tracing::info!("Unloaded idle LFM3-Audio-2B ONNX sessions after 15m inactivity");
                }
                if s.local_llm.maybe_unload_if_idle(llama_idle) {
                    tracing::info!("Stopped idle llama-server after 15m inactivity");
                }
            })
            .await;
        }
    });
    let app = build_router(state);

    let addr = format!("127.0.0.1:{port}");
    let listener = match TcpListener::bind(&addr).await {
        Ok(listener) => listener,
        Err(err) => {
            tracing::error!("failed to bind {addr}: {err}");
            std::process::exit(1);
        }
    };
    tracing::info!("omnivoice-engine (Rust) listening on http://{addr}");
    if let Err(err) = axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await
    {
        tracing::error!("omnivoice-engine server error: {err}");
        std::process::exit(1);
    }
    tracing::info!("omnivoice-engine shut down cleanly");
}

fn write_private_file(path: &std::path::Path, bytes: &[u8]) {
    use std::io::Write;
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(path)
        {
            let _ = file.write_all(bytes);
        }
    }
    #[cfg(not(unix))]
    {
        let _ = std::fs::write(path, bytes);
    }
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sigterm) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sigterm.recv().await;
        } else {
            std::future::pending::<()>().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}
