//! Personal Agent Harness runtime CLI & local daemon entrypoint.
//!
//! - Default invocation: prints `contracts/agents/v1-draft` `RuntimeHealth` JSON and exits `0`.
//! - `--self-check`: boots `RuntimeSupervisor` on Tokio, verifies health + zero idle inference +
//!   graceful shutdown, prints health JSON, and exits `0`.
//! - `--serve --port <u16> --token <token> [--state-dir <path>] [--max-concurrency <n>] [--queue-capacity <n>]`:
//!   binds loopback `127.0.0.1:<port>`, writes `daemon.json` (`0600`) when `--state-dir` is set,
//!   prints `READY_PORT=<actual_port>`, and serves the authenticated v1 API with graceful shutdown.

use std::io::Write;
use std::net::SocketAddr;
use std::path::PathBuf;

use harness_runtime::persistence::{
    now_ms, remove_daemon_descriptor_if_owned, write_daemon_descriptor, DaemonDescriptor,
};
use harness_runtime::server::{build_router, DaemonConfig, DaemonState};
use harness_runtime::supervisor::{RuntimeSupervisor, SupervisorConfig};
use harness_runtime::{RuntimeState, RUNTIME_VERSION};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();

    if args.iter().any(|a| a == "--serve") {
        let mut port: u16 = 0;
        let mut config = DaemonConfig::default();

        let mut i = 0;
        while i < args.len() {
            match args[i].as_str() {
                "--port" if i + 1 < args.len() => {
                    port = args[i + 1].parse().expect("valid --port u16");
                    i += 2;
                }
                "--token" if i + 1 < args.len() => {
                    config.token = args[i + 1].clone();
                    i += 2;
                }
                "--state-dir" if i + 1 < args.len() => {
                    config.state_dir = Some(PathBuf::from(&args[i + 1]));
                    i += 2;
                }
                "--max-concurrency" if i + 1 < args.len() => {
                    config.max_concurrent_jobs =
                        args[i + 1].parse().expect("valid --max-concurrency usize");
                    i += 2;
                }
                "--queue-capacity" if i + 1 < args.len() => {
                    config.queue_capacity =
                        args[i + 1].parse().expect("valid --queue-capacity usize");
                    i += 2;
                }
                _ => i += 1,
            }
        }

        #[cfg(feature = "pairing-preview")]
        seed_preview(config.state_dir.as_deref().expect("preview directory"));

        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .enable_all()
            .build()
            .expect("build tokio runtime");

        rt.block_on(async move {
            let state_dir_for_desc = config.state_dir.clone();
            let token_for_desc = config.token.clone();
            let (state, shutdown_rx) = DaemonState::new_with_shutdown(config);
            let app = build_router(state.clone());

            let listener = tokio::net::TcpListener::bind(SocketAddr::from(([127, 0, 0, 1], port)))
                .await
                .expect("bind loopback 127.0.0.1");
            let actual_port = listener.local_addr().expect("local_addr").port();
            let pid = std::process::id();

            if let Some(ref dir) = state_dir_for_desc {
                let desc = DaemonDescriptor {
                    pid,
                    port: actual_port,
                    token: token_for_desc,
                    started_at_ms: now_ms(),
                    runtime_version: RUNTIME_VERSION.to_string(),
                };
                if let Err(err) = write_daemon_descriptor(dir, &desc) {
                    eprintln!("warning: failed to write daemon.json: {err}");
                }
            }

            println!("READY_PORT={actual_port}");
            let _ = std::io::stdout().flush();

            axum::serve(listener, app)
                .with_graceful_shutdown(async move {
                    let _ = shutdown_rx.await;
                })
                .await
                .expect("axum serve failed");

            state.shutdown_gracefully().await;
            if let Some(ref dir) = state_dir_for_desc {
                remove_daemon_descriptor_if_owned(dir, pid);
            }
        });
    } else if args.iter().any(|a| a == "--self-check") {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_time()
            .build()
            .expect("build tokio runtime");

        let health = rt.block_on(async {
            let supervisor = RuntimeSupervisor::start(SupervisorConfig::default());
            let health = supervisor.health().await.expect("supervisor health");
            assert_eq!(health.idle_inference_calls, 0);
            assert!(health.is_simulated);
            supervisor
                .shutdown()
                .await
                .expect("supervisor graceful shutdown");
            health
        });

        println!("{}", health.to_json());
    } else {
        let state = RuntimeState::new();
        let health = state.health();
        println!("{}", health.to_json());
    }
}

#[cfg(feature = "pairing-preview")]
fn seed_preview(dir: &std::path::Path) {
    use harness_runtime::persistence::{save_store, PersistedStore};
    assert!(dir
        .file_name()
        .unwrap()
        .to_string_lossy()
        .starts_with("abya-wifi-preview-"));
    assert!(dir.read_dir().unwrap().next().is_none());
    let now = now_ms();
    let store: PersistedStore = serde_json::from_value(serde_json::json!({
        "agents":{"guide":{"id":"guide","name":"Preview Guide","role":"guide","workspace_id":"sample",
            "availability":"active","revision":1,"capabilities":["knowledge.read"],"is_orchestrator":true,
            "created_at_ms":now,"updated_at_ms":now}},
        "conversations":{"walk":{"id":"walk","title":"Sample park walk","agent_id":"guide","workspace_id":"sample",
            "status":"active","created_at_ms":now,"updated_at_ms":now,"message_count":2,"last_message_preview":"Try a 20-minute loop through the park."}},
        "messages":{"walk":[
            {"id":"first","conversation_id":"walk","role":"user","agent_id":"guide","content":"Plan a short walk.","created_at_ms":now},
            {"id":"second","conversation_id":"walk","role":"assistant","agent_id":"guide","content":"Try a 20-minute loop through the park.","created_at_ms":now}
        ]},
        "knowledge":{"note":{"id":"note","use_as_memory":true,"title":"Walking preference","scope":"agent",
            "owner_id":"guide","source_authority":"owner","content":"I prefer walking routes under 30 minutes.","revision":1,"created_at_ms":now}}
    })).expect("valid preview fixture");
    save_store(dir, &store).expect("save preview");
}
