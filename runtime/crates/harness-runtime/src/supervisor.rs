//! Bounded Tokio runtime supervisor for Personal Agent Harness (CORE-01 / TDR-AGENTS-002).
//!
//! Enforces:
//! - Bounded concurrency (`tokio::sync::Semaphore`)
//! - Bounded normal job queue (`tokio::sync::mpsc::channel`)
//! - Dedicated high-priority emergency control lane (`biased` select)
//! - Persistent emergency-stop latch preventing further task admission until explicitly reset
//! - Zero live inference (`is_simulated = true`, `idle_inference_calls == 0`, IF-05)
//! - Cooperative cancellation distinguishing local cancellation from uncertain external side effects
//! - Nested delegation releasing parent permit before awaiting child (no retained-permit deadlock)
//! - Per-task timeout enforcement and panic isolation via `tokio::spawn` `JoinHandle`
//! - Bounded graceful shutdown and atomic state checkpoint / restart reconciliation

use std::collections::BTreeMap;
use std::fmt;
use std::fs;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use harness_domain::{AgentId, ExecutionStatus, TaskId};
use tokio::sync::{mpsc, oneshot, OwnedSemaphorePermit, Semaphore};
use tokio::task::JoinHandle;

use crate::{HealthStatus, RuntimeHealth, CONTRACT_VERSION, RUNTIME_VERSION};

/// Configuration for `RuntimeSupervisor`.
#[derive(Debug, Clone)]
pub struct SupervisorConfig {
    pub max_concurrent_jobs: usize,
    pub queue_capacity: usize,
    pub shutdown_timeout_ms: u64,
    pub state_file: Option<PathBuf>,
    pub initial_emergency_stopped: bool,
}

impl Default for SupervisorConfig {
    fn default() -> Self {
        Self {
            max_concurrent_jobs: 4,
            queue_capacity: 32,
            shutdown_timeout_ms: 500,
            state_file: None,
            initial_emergency_stopped: false,
        }
    }
}

/// Live supervisor metrics for health and diagnostics endpoints.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SupervisorMetrics {
    pub active_executions: usize,
    pub queued_executions: usize,
    pub max_concurrent_jobs: usize,
    pub queue_capacity: usize,
    pub emergency_stopped: bool,
    pub accepting_jobs: bool,
}

/// Execution context passed to managed daemon tasks.
/// Supports releasing the concurrency permit before waiting on a delegated child task.
pub struct ManagedContext {
    pub cancel_flag: Arc<AtomicBool>,
    semaphore: Arc<Semaphore>,
    permit: Option<OwnedSemaphorePermit>,
}

impl ManagedContext {
    /// Releases the held concurrency permit before awaiting a child execution (prevents deadlock).
    pub fn release_permit(&mut self) {
        self.permit = None;
    }

    /// Re-acquires a concurrency permit after a child execution finishes.
    pub async fn reacquire_permit(&mut self) -> bool {
        if self.permit.is_some() {
            return true;
        }
        match self.semaphore.clone().acquire_owned().await {
            Ok(p) => {
                self.permit = Some(p);
                true
            }
            Err(_) => false,
        }
    }
}

pub type ManagedWorkFn =
    Box<dyn FnOnce(ManagedContext) -> Pin<Box<dyn Future<Output = ExecutionStatus> + Send>> + Send>;

/// Deterministic simulated execution workload (zero live inference).
#[derive(Debug, Clone)]
pub enum SimulatedJobKind {
    Sleep {
        duration_ms: u64,
        uncertain_external_effect: bool,
    },
    DelegateToChild {
        child_task_id: TaskId,
        child_duration_ms: u64,
    },
    Panic {
        message: String,
    },
}

/// A simulated execution request submitted to `RuntimeSupervisor`.
#[derive(Debug, Clone)]
pub struct SimulatedJob {
    pub task_id: TaskId,
    pub agent_id: AgentId,
    pub kind: SimulatedJobKind,
}

enum QueuedTask {
    Simulated(SimulatedJob),
    Managed {
        task_id: TaskId,
        timeout_ms: u64,
        work: ManagedWorkFn,
    },
}

impl QueuedTask {
    fn task_id(&self) -> &TaskId {
        match self {
            QueuedTask::Simulated(j) => &j.task_id,
            QueuedTask::Managed { task_id, .. } => task_id,
        }
    }
}

/// Outcome of a cooperative cancellation request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CancellationOutcome {
    NotFound,
    QueuedCancelled,
    ActiveCancelled {
        local_cancelled: bool,
        remote_uncertain: bool,
    },
}

/// Outcome of startup reconciliation for an interrupted job.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReconcileOutcome {
    InterruptedReconciled,
    UncertainReconciliationRequired,
    Completed,
}

/// Record produced by `reconcile_interrupted`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReconciledRecord {
    pub task_id: String,
    pub outcome: ReconcileOutcome,
    pub auto_replayed: bool,
}

/// Errors returned by `RuntimeSupervisor`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SupervisorError {
    QueueFull,
    EmergencyStopped,
    ShuttingDown,
    ShutdownTimeout,
    ControlChannelClosed,
}

impl fmt::Display for SupervisorError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SupervisorError::QueueFull => write!(f, "job queue is full"),
            SupervisorError::EmergencyStopped => {
                write!(
                    f,
                    "runtime is in emergency stop state; new tasks are blocked"
                )
            }
            SupervisorError::ShuttingDown => write!(f, "runtime supervisor is shutting down"),
            SupervisorError::ShutdownTimeout => {
                write!(f, "graceful shutdown exceeded configured deadline")
            }
            SupervisorError::ControlChannelClosed => write!(f, "control channel closed"),
        }
    }
}

impl std::error::Error for SupervisorError {}

#[derive(Debug)]
struct ExecutionEntry {
    status: ExecutionStatus,
    cancel_flag: Arc<AtomicBool>,
    uncertain_external_effect: bool,
}

enum ControlCommand {
    Health(oneshot::Sender<RuntimeHealth>),
    CancelExecution {
        task_id: TaskId,
        reply: oneshot::Sender<CancellationOutcome>,
    },
    EmergencyStop(oneshot::Sender<usize>),
    ResetEmergencyStop(oneshot::Sender<()>),
    Shutdown(oneshot::Sender<Result<(), SupervisorError>>),
}

struct SharedState {
    executions: Mutex<BTreeMap<TaskId, ExecutionEntry>>,
    idle_inference_calls: AtomicU64,
    accepting_jobs: AtomicBool,
    emergency_stopped: AtomicBool,
    max_concurrent_jobs: usize,
    queue_capacity: usize,
    state_file: Option<PathBuf>,
}

impl SharedState {
    fn checkpoint(&self) {
        let Some(ref path) = self.state_file else {
            return;
        };
        let guard = self.executions.lock().unwrap();
        let mut content = String::new();
        for (id, entry) in guard.iter() {
            content.push_str(&format!(
                "{}|{}|{}\n",
                id.as_str(),
                entry.status.as_wire_str(),
                entry.uncertain_external_effect
            ));
        }
        drop(guard);
        let _ = write_checkpoint_atomic(path, &content);
    }
}

/// Atomically writes a state checkpoint file using a temporary sibling + rename.
pub fn write_checkpoint_atomic(path: &Path, content: &str) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, content)?;
    fs::rename(&tmp, path)?;
    Ok(())
}

/// Reconciles interrupted jobs from a durable checkpoint file on startup.
///
/// Never blindly replays external side effects (`auto_replayed` is always `false`).
pub fn reconcile_interrupted(path: &Path) -> Vec<ReconciledRecord> {
    let Ok(content) = fs::read_to_string(path) else {
        return Vec::new();
    };
    let mut records = Vec::new();
    for line in content.lines() {
        let mut parts = line.split('|');
        let Some(task_id) = parts.next() else {
            continue;
        };
        let Some(status) = parts.next() else {
            continue;
        };
        let external_effect = parts.next() == Some("true");
        let outcome = match (status, external_effect) {
            ("running" | "waiting", true) => ReconcileOutcome::UncertainReconciliationRequired,
            ("running" | "waiting" | "queued", false) => ReconcileOutcome::InterruptedReconciled,
            ("completed", _) => ReconcileOutcome::Completed,
            _ => ReconcileOutcome::InterruptedReconciled,
        };
        records.push(ReconciledRecord {
            task_id: task_id.to_string(),
            outcome,
            auto_replayed: false,
        });
    }
    records
}

/// Bounded async runtime supervisor backed by Tokio.
pub struct RuntimeSupervisor {
    job_tx: mpsc::Sender<QueuedTask>,
    ctrl_tx: mpsc::Sender<ControlCommand>,
    shared: Arc<SharedState>,
    loop_handle: Mutex<Option<JoinHandle<()>>>,
}

impl RuntimeSupervisor {
    /// Boots the supervisor loop on the current Tokio runtime.
    pub fn start(config: SupervisorConfig) -> Self {
        let max_jobs = config.max_concurrent_jobs.max(1);
        let queue_cap = config.queue_capacity.max(1);
        let (job_tx, mut job_rx) = mpsc::channel::<QueuedTask>(queue_cap);
        let (ctrl_tx, mut ctrl_rx) = mpsc::channel::<ControlCommand>(64);

        let shared = Arc::new(SharedState {
            executions: Mutex::new(BTreeMap::new()),
            idle_inference_calls: AtomicU64::new(0),
            accepting_jobs: AtomicBool::new(true),
            emergency_stopped: AtomicBool::new(config.initial_emergency_stopped),
            max_concurrent_jobs: max_jobs,
            queue_capacity: queue_cap,
            state_file: config.state_file,
        });

        let semaphore = Arc::new(Semaphore::new(max_jobs));
        let loop_shared = Arc::clone(&shared);
        let shutdown_timeout = Duration::from_millis(config.shutdown_timeout_ms);

        let loop_handle = tokio::spawn(async move {
            let mut active_handles: Vec<JoinHandle<()>> = Vec::new();

            loop {
                // `biased` ensures emergency control commands ALWAYS preempt a saturated job queue.
                tokio::select! {
                    biased;

                    Some(cmd) = ctrl_rx.recv() => {
                        match cmd {
                            ControlCommand::Health(reply) => {
                                let health = RuntimeHealth {
                                    contract_version: CONTRACT_VERSION,
                                    status: if loop_shared.emergency_stopped.load(Ordering::SeqCst) {
                                        HealthStatus::Degraded
                                    } else {
                                        HealthStatus::Ok
                                    },
                                    runtime_version: RUNTIME_VERSION,
                                    is_simulated: true,
                                    idle_inference_calls: loop_shared
                                        .idle_inference_calls
                                        .load(Ordering::SeqCst),
                                };
                                let _ = reply.send(health);
                            }
                            ControlCommand::CancelExecution { task_id, reply } => {
                                let outcome = cancel_entry(&loop_shared, &task_id);
                                loop_shared.checkpoint();
                                let _ = reply.send(outcome);
                            }
                            ControlCommand::EmergencyStop(reply) => {
                                loop_shared.emergency_stopped.store(true, Ordering::SeqCst);
                                let count = emergency_stop_all(&loop_shared);
                                loop_shared.checkpoint();
                                let _ = reply.send(count);
                            }
                            ControlCommand::ResetEmergencyStop(reply) => {
                                loop_shared.emergency_stopped.store(false, Ordering::SeqCst);
                                let _ = reply.send(());
                            }
                            ControlCommand::Shutdown(reply) => {
                                loop_shared.accepting_jobs.store(false, Ordering::SeqCst);
                                let _ = emergency_stop_all(&loop_shared);
                                let res = tokio::time::timeout(shutdown_timeout, async {
                                    for h in active_handles.drain(..) {
                                        let _ = h.await;
                                    }
                                })
                                .await;
                                loop_shared.checkpoint();
                                let outcome = match res {
                                    Ok(()) => Ok(()),
                                    Err(_) => Err(SupervisorError::ShutdownTimeout),
                                };
                                let _ = reply.send(outcome);
                                break;
                            }
                        }
                    }

                    Some(task) = job_rx.recv() => {
                        active_handles.retain(|h| !h.is_finished());
                        let handle = spawn_supervised_task(
                            task,
                            Arc::clone(&semaphore),
                            Arc::clone(&loop_shared),
                        );
                        active_handles.push(handle);
                    }

                    else => break,
                }
            }
        });

        Self {
            job_tx,
            ctrl_tx,
            shared,
            loop_handle: Mutex::new(Some(loop_handle)),
        }
    }

    /// Submits a simulated job without blocking. Rejects immediately with `EmergencyStopped` or `QueueFull`.
    pub fn try_submit(&self, job: SimulatedJob) -> Result<(), SupervisorError> {
        if !self.shared.accepting_jobs.load(Ordering::SeqCst) {
            return Err(SupervisorError::ShuttingDown);
        }
        if self.shared.emergency_stopped.load(Ordering::SeqCst) {
            return Err(SupervisorError::EmergencyStopped);
        }

        let uncertain = matches!(
            job.kind,
            SimulatedJobKind::Sleep {
                uncertain_external_effect: true,
                ..
            }
        );

        let task_id = job.task_id.clone();
        self.register_and_enqueue(task_id, uncertain, QueuedTask::Simulated(job))
    }

    /// Submits a managed async task (e.g. daemon simulated inference execution) with timeout and cancellation.
    pub fn try_submit_managed(
        &self,
        task_id: TaskId,
        timeout_ms: u64,
        uncertain_external_effect: bool,
        work: ManagedWorkFn,
    ) -> Result<Arc<AtomicBool>, SupervisorError> {
        if !self.shared.accepting_jobs.load(Ordering::SeqCst) {
            return Err(SupervisorError::ShuttingDown);
        }
        if self.shared.emergency_stopped.load(Ordering::SeqCst) {
            return Err(SupervisorError::EmergencyStopped);
        }

        let cancel_flag = Arc::new(AtomicBool::new(false));
        {
            let mut guard = self.shared.executions.lock().unwrap();
            guard.insert(
                task_id.clone(),
                ExecutionEntry {
                    status: ExecutionStatus::Queued,
                    cancel_flag: Arc::clone(&cancel_flag),
                    uncertain_external_effect,
                },
            );
        }

        let queued = QueuedTask::Managed {
            task_id: task_id.clone(),
            timeout_ms,
            work,
        };
        match self.job_tx.try_send(queued) {
            Ok(()) => {
                self.shared.checkpoint();
                Ok(cancel_flag)
            }
            Err(mpsc::error::TrySendError::Full(rejected)) => {
                self.shared
                    .executions
                    .lock()
                    .unwrap()
                    .remove(rejected.task_id());
                Err(SupervisorError::QueueFull)
            }
            Err(mpsc::error::TrySendError::Closed(rejected)) => {
                self.shared
                    .executions
                    .lock()
                    .unwrap()
                    .remove(rejected.task_id());
                Err(SupervisorError::ShuttingDown)
            }
        }
    }

    fn register_and_enqueue(
        &self,
        task_id: TaskId,
        uncertain: bool,
        task: QueuedTask,
    ) -> Result<(), SupervisorError> {
        {
            let mut guard = self.shared.executions.lock().unwrap();
            guard.insert(
                task_id,
                ExecutionEntry {
                    status: ExecutionStatus::Queued,
                    cancel_flag: Arc::new(AtomicBool::new(false)),
                    uncertain_external_effect: uncertain,
                },
            );
        }

        match self.job_tx.try_send(task) {
            Ok(()) => {
                self.shared.checkpoint();
                Ok(())
            }
            Err(mpsc::error::TrySendError::Full(rejected)) => {
                self.shared
                    .executions
                    .lock()
                    .unwrap()
                    .remove(rejected.task_id());
                Err(SupervisorError::QueueFull)
            }
            Err(mpsc::error::TrySendError::Closed(rejected)) => {
                self.shared
                    .executions
                    .lock()
                    .unwrap()
                    .remove(rejected.task_id());
                Err(SupervisorError::ShuttingDown)
            }
        }
    }

    /// Queries runtime health over the high-priority emergency control lane.
    pub async fn health(&self) -> Result<RuntimeHealth, SupervisorError> {
        let (tx, rx) = oneshot::channel();
        self.ctrl_tx
            .send(ControlCommand::Health(tx))
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        rx.await.map_err(|_| SupervisorError::ControlChannelClosed)
    }

    /// Requests cooperative cancellation over the high-priority emergency control lane.
    pub async fn cancel_execution(
        &self,
        task_id: TaskId,
    ) -> Result<CancellationOutcome, SupervisorError> {
        let (tx, rx) = oneshot::channel();
        self.ctrl_tx
            .send(ControlCommand::CancelExecution { task_id, reply: tx })
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        rx.await.map_err(|_| SupervisorError::ControlChannelClosed)
    }

    /// Cancels all queued and active executions AND latches `emergency_stopped = true`.
    pub async fn emergency_stop(&self) -> Result<usize, SupervisorError> {
        let (tx, rx) = oneshot::channel();
        self.ctrl_tx
            .send(ControlCommand::EmergencyStop(tx))
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        rx.await.map_err(|_| SupervisorError::ControlChannelClosed)
    }

    /// Explicitly clears the emergency-stop latch so new executions can be admitted again.
    pub async fn reset_emergency_stop(&self) -> Result<(), SupervisorError> {
        let (tx, rx) = oneshot::channel();
        self.ctrl_tx
            .send(ControlCommand::ResetEmergencyStop(tx))
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        rx.await.map_err(|_| SupervisorError::ControlChannelClosed)
    }

    pub fn is_emergency_stopped(&self) -> bool {
        self.shared.emergency_stopped.load(Ordering::SeqCst)
    }

    pub fn metrics(&self) -> SupervisorMetrics {
        let guard = self.shared.executions.lock().unwrap();
        let mut active = 0usize;
        let mut queued = 0usize;
        for entry in guard.values() {
            match entry.status {
                ExecutionStatus::Running | ExecutionStatus::Waiting => active += 1,
                ExecutionStatus::Queued => queued += 1,
                _ => {}
            }
        }
        SupervisorMetrics {
            active_executions: active,
            queued_executions: queued,
            max_concurrent_jobs: self.shared.max_concurrent_jobs,
            queue_capacity: self.shared.queue_capacity,
            emergency_stopped: self.shared.emergency_stopped.load(Ordering::SeqCst),
            accepting_jobs: self.shared.accepting_jobs.load(Ordering::SeqCst),
        }
    }

    /// Returns the current lifecycle status of an execution, if known.
    pub fn execution_status(&self, task_id: &TaskId) -> Option<ExecutionStatus> {
        self.shared
            .executions
            .lock()
            .unwrap()
            .get(task_id)
            .map(|e| e.status)
    }

    /// Returns the total idle inference call count (strictly `0` per IF-05).
    pub fn idle_inference_calls(&self) -> u64 {
        self.shared.idle_inference_calls.load(Ordering::SeqCst)
    }

    /// Performs bounded graceful shutdown within `SupervisorConfig::shutdown_timeout_ms`.
    pub async fn shutdown(&self) -> Result<(), SupervisorError> {
        let (tx, rx) = oneshot::channel();
        self.ctrl_tx
            .send(ControlCommand::Shutdown(tx))
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        let res = rx
            .await
            .map_err(|_| SupervisorError::ControlChannelClosed)?;
        let handle = self.loop_handle.lock().unwrap().take();
        if let Some(h) = handle {
            let _ = h.await;
        }
        res
    }
}

fn cancel_entry(shared: &SharedState, task_id: &TaskId) -> CancellationOutcome {
    let mut guard = shared.executions.lock().unwrap();
    let Some(entry) = guard.get_mut(task_id) else {
        return CancellationOutcome::NotFound;
    };
    entry.cancel_flag.store(true, Ordering::SeqCst);
    match entry.status {
        ExecutionStatus::Queued => {
            entry.status = ExecutionStatus::Cancelled;
            CancellationOutcome::QueuedCancelled
        }
        ExecutionStatus::Running | ExecutionStatus::Waiting => {
            CancellationOutcome::ActiveCancelled {
                local_cancelled: true,
                remote_uncertain: entry.uncertain_external_effect,
            }
        }
        ExecutionStatus::Completed | ExecutionStatus::Failed | ExecutionStatus::Cancelled => {
            CancellationOutcome::NotFound
        }
    }
}

fn emergency_stop_all(shared: &SharedState) -> usize {
    let mut guard = shared.executions.lock().unwrap();
    let mut cancelled = 0;
    for entry in guard.values_mut() {
        if !entry.status.is_terminal() {
            entry.cancel_flag.store(true, Ordering::SeqCst);
            if entry.status == ExecutionStatus::Queued {
                entry.status = ExecutionStatus::Cancelled;
            }
            cancelled += 1;
        }
    }
    cancelled
}

fn transition_status(shared: &SharedState, task_id: &TaskId, next: ExecutionStatus) {
    let mut guard = shared.executions.lock().unwrap();
    if let Some(entry) = guard.get_mut(task_id) {
        if let Ok(updated) = entry.status.transition_to(next) {
            entry.status = updated;
        }
    }
    drop(guard);
    shared.checkpoint();
}

fn spawn_supervised_task(
    task: QueuedTask,
    semaphore: Arc<Semaphore>,
    shared: Arc<SharedState>,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        let task_id = task.task_id().clone();
        let cancel_flag = {
            let guard = shared.executions.lock().unwrap();
            match guard.get(&task_id) {
                Some(e) if e.status == ExecutionStatus::Cancelled => return,
                Some(e) => Arc::clone(&e.cancel_flag),
                None => return,
            }
        };

        let permit = match semaphore.clone().acquire_owned().await {
            Ok(p) => p,
            Err(_) => return,
        };

        if cancel_flag.load(Ordering::SeqCst) {
            transition_status(&shared, &task_id, ExecutionStatus::Cancelled);
            return;
        }

        transition_status(&shared, &task_id, ExecutionStatus::Running);

        let worker_shared = Arc::clone(&shared);
        let worker_task_id = task_id.clone();
        let worker_cancel = Arc::clone(&cancel_flag);
        let worker_sem = Arc::clone(&semaphore);

        let inner = tokio::spawn(async move {
            match task {
                QueuedTask::Simulated(job) => match job.kind {
                    SimulatedJobKind::Sleep { duration_ms, .. } => {
                        let _held = permit;
                        let step = Duration::from_millis(5);
                        let mut elapsed = 0u64;
                        while elapsed < duration_ms {
                            if worker_cancel.load(Ordering::SeqCst) {
                                return ExecutionStatus::Cancelled;
                            }
                            tokio::time::sleep(step).await;
                            elapsed = elapsed.saturating_add(5);
                        }
                        ExecutionStatus::Completed
                    }
                    SimulatedJobKind::DelegateToChild {
                        child_task_id,
                        child_duration_ms,
                    } => {
                        transition_status(
                            &worker_shared,
                            &worker_task_id,
                            ExecutionStatus::Waiting,
                        );
                        drop(permit);

                        let child_permit = worker_sem.clone().acquire_owned().await.unwrap();
                        tokio::time::sleep(Duration::from_millis(child_duration_ms)).await;
                        drop(child_permit);

                        let _reacquired = worker_sem.acquire_owned().await.unwrap();
                        transition_status(
                            &worker_shared,
                            &worker_task_id,
                            ExecutionStatus::Running,
                        );
                        let _ = child_task_id;
                        ExecutionStatus::Completed
                    }
                    SimulatedJobKind::Panic { message } => {
                        let _held = permit;
                        panic!("{message}");
                    }
                },
                QueuedTask::Managed {
                    timeout_ms, work, ..
                } => {
                    let ctx = ManagedContext {
                        cancel_flag: Arc::clone(&worker_cancel),
                        semaphore: Arc::clone(&worker_sem),
                        permit: Some(permit),
                    };
                    if timeout_ms > 0 {
                        match tokio::time::timeout(Duration::from_millis(timeout_ms), work(ctx))
                            .await
                        {
                            Ok(status) => status,
                            Err(_) => {
                                worker_cancel.store(true, Ordering::SeqCst);
                                ExecutionStatus::Failed
                            }
                        }
                    } else {
                        work(ctx).await
                    }
                }
            }
        });

        let final_status = match inner.await {
            Ok(status) => status,
            Err(_) => ExecutionStatus::Failed, // Panic isolated cleanly
        };
        transition_status(&shared, &task_id, final_status);
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tid(s: &str) -> TaskId {
        TaskId::new(s).unwrap()
    }

    fn aid(s: &str) -> AgentId {
        AgentId::new(s).unwrap()
    }

    #[tokio::test]
    async fn cold_start_health_and_zero_idle_inference() {
        let sup = RuntimeSupervisor::start(SupervisorConfig::default());
        let health = sup.health().await.expect("health");
        assert!(health.is_simulated);
        assert_eq!(health.idle_inference_calls, 0);
        assert_eq!(sup.idle_inference_calls(), 0);
        sup.shutdown().await.expect("graceful shutdown");
    }

    #[tokio::test]
    async fn queue_saturation_rejected_and_emergency_stop_blocks_further_admission() {
        let sup = RuntimeSupervisor::start(SupervisorConfig {
            max_concurrent_jobs: 1,
            queue_capacity: 2,
            shutdown_timeout_ms: 500,
            state_file: None,
            initial_emergency_stopped: false,
        });

        for i in 0..3 {
            let _ = sup.try_submit(SimulatedJob {
                task_id: tid(&format!("job-{i}")),
                agent_id: aid("agent-1"),
                kind: SimulatedJobKind::Sleep {
                    duration_ms: 200,
                    uncertain_external_effect: false,
                },
            });
        }
        let mut saw_full = false;
        for i in 3..10 {
            if sup.try_submit(SimulatedJob {
                task_id: tid(&format!("job-{i}")),
                agent_id: aid("agent-1"),
                kind: SimulatedJobKind::Sleep {
                    duration_ms: 200,
                    uncertain_external_effect: false,
                },
            }) == Err(SupervisorError::QueueFull)
            {
                saw_full = true;
                break;
            }
        }
        assert!(saw_full, "expected QueueFull on saturated queue");

        let health = tokio::time::timeout(Duration::from_millis(100), sup.health())
            .await
            .expect("health did not time out")
            .expect("health ok");
        assert_eq!(health.idle_inference_calls, 0);

        let stopped = sup.emergency_stop().await.expect("emergency stop");
        assert!(stopped >= 1);
        assert!(sup.is_emergency_stopped());

        // Further admission must be blocked until explicit reset
        let blocked = sup.try_submit(SimulatedJob {
            task_id: tid("after-stop"),
            agent_id: aid("agent-1"),
            kind: SimulatedJobKind::Sleep {
                duration_ms: 10,
                uncertain_external_effect: false,
            },
        });
        assert_eq!(blocked, Err(SupervisorError::EmergencyStopped));

        // Reset emergency stop -> admission resumes
        sup.reset_emergency_stop().await.expect("reset");
        assert!(!sup.is_emergency_stopped());
        assert!(sup
            .try_submit(SimulatedJob {
                task_id: tid("after-reset"),
                agent_id: aid("agent-1"),
                kind: SimulatedJobKind::Sleep {
                    duration_ms: 10,
                    uncertain_external_effect: false,
                },
            })
            .is_ok());

        sup.shutdown().await.expect("shutdown");
    }

    #[tokio::test]
    async fn active_cancellation_distinguishes_uncertain_external_effect() {
        let sup = RuntimeSupervisor::start(SupervisorConfig::default());
        let id = tid("ext-job-1");
        sup.try_submit(SimulatedJob {
            task_id: id.clone(),
            agent_id: aid("agent-1"),
            kind: SimulatedJobKind::Sleep {
                duration_ms: 500,
                uncertain_external_effect: true,
            },
        })
        .unwrap();

        tokio::time::sleep(Duration::from_millis(20)).await;
        let outcome = sup.cancel_execution(id.clone()).await.unwrap();
        assert_eq!(
            outcome,
            CancellationOutcome::ActiveCancelled {
                local_cancelled: true,
                remote_uncertain: true
            }
        );

        tokio::time::sleep(Duration::from_millis(30)).await;
        assert_eq!(sup.execution_status(&id), Some(ExecutionStatus::Cancelled));
        sup.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn nested_delegation_with_single_permit_avoids_deadlock() {
        let sup = RuntimeSupervisor::start(SupervisorConfig {
            max_concurrent_jobs: 1,
            queue_capacity: 4,
            shutdown_timeout_ms: 500,
            state_file: None,
            initial_emergency_stopped: false,
        });

        let parent_id = tid("parent-1");
        sup.try_submit(SimulatedJob {
            task_id: parent_id.clone(),
            agent_id: aid("agent-lead"),
            kind: SimulatedJobKind::DelegateToChild {
                child_task_id: tid("child-1"),
                child_duration_ms: 15,
            },
        })
        .unwrap();

        let completed = tokio::time::timeout(Duration::from_millis(300), async {
            loop {
                if sup.execution_status(&parent_id) == Some(ExecutionStatus::Completed) {
                    break true;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("nested delegation must not deadlock with 1 permit");
        assert!(completed);
        sup.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn panic_is_supervised_without_crashing_runtime() {
        let sup = RuntimeSupervisor::start(SupervisorConfig::default());
        let bad_id = tid("panic-job");
        sup.try_submit(SimulatedJob {
            task_id: bad_id.clone(),
            agent_id: aid("agent-1"),
            kind: SimulatedJobKind::Panic {
                message: "simulated crash".into(),
            },
        })
        .unwrap();

        tokio::time::sleep(Duration::from_millis(30)).await;
        assert_eq!(sup.execution_status(&bad_id), Some(ExecutionStatus::Failed));

        let good_id = tid("good-job");
        sup.try_submit(SimulatedJob {
            task_id: good_id.clone(),
            agent_id: aid("agent-1"),
            kind: SimulatedJobKind::Sleep {
                duration_ms: 10,
                uncertain_external_effect: false,
            },
        })
        .unwrap();
        tokio::time::sleep(Duration::from_millis(40)).await;
        assert_eq!(
            sup.execution_status(&good_id),
            Some(ExecutionStatus::Completed)
        );
        sup.shutdown().await.unwrap();
    }

    #[test]
    fn restart_reconciliation_never_blindly_replays_uncertain_side_effects() {
        let path = std::env::temp_dir().join(format!(
            "harness-core01-reconcile-{}.state",
            std::process::id()
        ));
        write_checkpoint_atomic(
            &path,
            "task-local|running|false\ntask-ext|running|true\ntask-done|completed|false\n",
        )
        .expect("write checkpoint");

        let records = reconcile_interrupted(&path);
        let _ = fs::remove_file(&path);

        assert_eq!(records.len(), 3);
        assert_eq!(records[0].outcome, ReconcileOutcome::InterruptedReconciled);
        assert!(!records[0].auto_replayed);
        assert_eq!(
            records[1].outcome,
            ReconcileOutcome::UncertainReconciliationRequired
        );
        assert!(!records[1].auto_replayed);
        assert_eq!(records[2].outcome, ReconcileOutcome::Completed);
        assert!(!records[2].auto_replayed);
    }
}
