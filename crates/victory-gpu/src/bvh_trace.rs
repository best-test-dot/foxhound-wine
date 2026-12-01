//! Diagnostics of the ray-tracing structure builder (`VICTORY_BVH_BUILDER=1`):
//! what each of its stages does, frame by frame, and where its time goes.
//! On whenever the builder is allowed, unless `VICTORY_BVH_TRACE=0`.
//!
//! Every dispatch or indirect execution of a builder pipeline is counted by
//! its stage (the program's hash) and by what came of it: run, or dropped and
//! why (the builder off or resting, no host pipeline, not bound). The CPU
//! time of recording it is counted too, and apart from it the time of binding
//! it, which holds the preparation of title memory by address
//! (`crate::memory`) for it.
//!
//! The log gets:
//! - a line for each of the first `VICTORY_BVH_TRACE_FRAMES` (60) frames in
//!   which a builder pipeline was asked for, and for every later frame whose
//!   builder recording took 50 ms or more or dropped a stage (at most 2,000
//!   lines): dispatches, groups, CPU and binding time, drops by reason, the
//!   time since the frame before, the process's memory;
//! - every 5 seconds the stages that took the most CPU time, with their
//!   counts, and the sums;
//! - when no frame comes for 2 s after the builder was asked for, what it
//!   was doing then (`watch`), every 2 s while it lasts;
//! - each time the builder rests (a stage could not be bound), which stage
//!   and why (at most 500 lines, then a count).
//!
//! The card's time for each stage comes from a run with
//! `VICTORY_GPU_TIMING=1 VICTORY_D3D12_DRED=1` (each list then sent on its own
//! and timed; slow, for where and not how fast).

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::object::This;

/// Whether builder stages are traced.
pub(crate) fn on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| {
        std::env::var_os("VICTORY_BVH_BUILDER").is_some_and(|v| v == "1")
            && std::env::var_os("VICTORY_BVH_TRACE").is_none_or(|v| v != "0")
    })
}

fn first_frames() -> u64 {
    static N: OnceLock<u64> = OnceLock::new();
    *N.get_or_init(|| std::env::var("VICTORY_BVH_TRACE_FRAMES").ok().and_then(|v| v.parse().ok()).unwrap_or(60))
}

/// What came of a stage's dispatch.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Outcome {
    Ran,
    /// The builder is off: not all of its pipelines have host pipelines.
    Off,
    /// The builder rests this frame and the next (a stage was not bound).
    Resting,
    /// Not allowed (`VICTORY_BVH_BUILDER` unset): not counted.
    NotAllowed,
    /// Its host pipeline is not there (still being made, or failed).
    NoHostPipeline,
    /// Its host pipeline is a graphics one.
    NotCompute,
    /// Binding failed (root arguments, memory by address).
    NotBound,
    /// Indirect execution refused by the host path (signature, arguments).
    IndirectRefused,
    /// Left out by a diagnostics switch.
    Skipped,
}

const OUTCOMES: usize = 9;

impl Outcome {
    fn index(self) -> usize {
        self as usize
    }
    const NAMES: [&'static str; OUTCOMES] =
        ["ran", "off", "resting", "not_allowed", "no_host_pipeline", "not_compute", "not_bound", "indirect_refused", "skipped"];
}

#[derive(Default, Clone)]
struct Tally {
    calls: u64,
    indirect: u64,
    groups: u64,
    cpu_us: u64,
    bind_us: u64,
    outcomes: [u64; OUTCOMES],
}

impl Tally {
    fn add(&mut self, o: &Tally) {
        self.calls += o.calls;
        self.indirect += o.indirect;
        self.groups += o.groups;
        self.cpu_us += o.cpu_us;
        self.bind_us += o.bind_us;
        for i in 0..OUTCOMES {
            self.outcomes[i] += o.outcomes[i];
        }
    }
    fn dropped(&self) -> String {
        let parts: Vec<String> = (1..OUTCOMES)
            .filter(|&i| self.outcomes[i] > 0)
            .map(|i| format!("{} {}", Outcome::NAMES[i], self.outcomes[i]))
            .collect();
        if parts.is_empty() { "none".into() } else { parts.join(", ") }
    }
}

struct State {
    /// The frame being counted.
    frame: u64,
    /// When the first record of `frame` came, and of the frame before.
    frame_start: Option<Instant>,
    this_frame: Tally,
    /// Distinct stages seen this frame.
    stages_this_frame: std::collections::HashSet<usize>,
    /// Frames with builder work so far, frame lines written.
    frames_seen: u64,
    lines: u64,
    /// By stage (title pipeline), since the last report.
    window: HashMap<usize, Tally>,
    window_frames: u64,
    window_start: Instant,
    /// Since the start.
    all: Tally,
    names: HashMap<usize, String>,
}

static STATE: Mutex<Option<State>> = Mutex::new(None);
static RESTS: AtomicU64 = AtomicU64::new(0);

/// The stage being recorded now (its title pipeline, 0: none) and since when
/// (microseconds from [`epoch`]); the last one that finished, and when.
static NOW_STAGE: AtomicU64 = AtomicU64::new(0);
static NOW_SINCE: AtomicU64 = AtomicU64::new(0);
static LAST_STAGE: AtomicU64 = AtomicU64::new(0);
static LAST_AT: AtomicU64 = AtomicU64::new(0);

fn epoch() -> Instant {
    static E: OnceLock<Instant> = OnceLock::new();
    *E.get_or_init(Instant::now)
}

fn now_us() -> u64 {
    epoch().elapsed().as_micros() as u64
}

/// A thread that, while the builder has run, logs a frame that does not
/// come for 2 s: what the builder was doing (a stage being recorded, for how
/// long; the last that finished, how long ago) and the process's memory.
/// Then every 2 s while it lasts, at most 200 lines.
fn watch() {
    static STARTED: OnceLock<()> = OnceLock::new();
    STARTED.get_or_init(|| {
        let _ = std::thread::Builder::new().name("bvh-trace-watch".into()).spawn(|| {
            let mut frame = crate::frame::current();
            let mut since = Instant::now();
            let mut said = 0u32;
            let mut next = Duration::from_secs(2);
            loop {
                std::thread::sleep(Duration::from_millis(250));
                let f = crate::frame::current();
                if f != frame {
                    if since.elapsed() >= Duration::from_secs(2) && said < 200 {
                        tracing::warn!(
                            frame = f,
                            stood_ms = since.elapsed().as_millis() as u64,
                            "structure builder watch: frames come again"
                        );
                    }
                    frame = f;
                    since = Instant::now();
                    next = Duration::from_secs(2);
                    continue;
                }
                if since.elapsed() < next || said >= 200 {
                    continue;
                }
                said += 1;
                next += Duration::from_secs(2);
                let t = now_us();
                let stage = NOW_STAGE.load(Relaxed);
                let last = LAST_STAGE.load(Relaxed);
                let (private, working) = memory_mb();
                tracing::warn!(
                    frame,
                    stood_ms = since.elapsed().as_millis() as u64,
                    recording = %known(stage),
                    recording_ms = if stage == 0 { 0 } else { t.saturating_sub(NOW_SINCE.load(Relaxed)) / 1000 },
                    last_finished = %known(last),
                    last_finished_ago_ms = t.saturating_sub(LAST_AT.load(Relaxed)) / 1000,
                    private_mb = private,
                    working_set_mb = working,
                    "structure builder watch: no new frame"
                );
            }
        });
    });
}

/// A builder stage being recorded: counted when dropped.
pub(crate) struct Stage {
    this: usize,
    started: Instant,
    bind_us: u64,
    indirect: bool,
    groups: u64,
    outcome: Outcome,
}

impl Stage {
    /// For a dispatch (`indirect` false: of `groups` groups) or an indirect
    /// execution (of at most `groups` records) of the title's pipeline `this`;
    /// `None` if it is not a builder stage or tracing is off.
    pub(crate) fn begin(this: This, indirect: bool, groups: u64) -> Option<Stage> {
        if !on() || !crate::pipeline::is_builder(this) {
            return None;
        }
        watch();
        NAMES.lock().unwrap_or_else(|e| e.into_inner()).entry(this as usize).or_insert_with(|| label(this as usize));
        NOW_SINCE.store(now_us(), Relaxed);
        NOW_STAGE.store(this as u64, Relaxed);
        Some(Stage { this: this as usize, started: Instant::now(), bind_us: 0, indirect, groups, outcome: Outcome::Ran })
    }

    pub(crate) fn set(&mut self, outcome: Outcome) {
        self.outcome = outcome;
    }

    pub(crate) fn outcome(&self) -> Outcome {
        self.outcome
    }

    pub(crate) fn set_groups(&mut self, groups: u64) {
        self.groups = groups;
    }

    /// Times a bind.
    pub(crate) fn bound<T>(&mut self, f: impl FnOnce() -> T) -> T {
        let t = Instant::now();
        let r = f();
        self.bind_us += t.elapsed().as_micros() as u64;
        r
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        NOW_STAGE.store(0, Relaxed);
        LAST_STAGE.store(self.this as u64, Relaxed);
        LAST_AT.store(now_us(), Relaxed);
        if self.outcome == Outcome::NotAllowed {
            return;
        }
        let cpu_us = self.started.elapsed().as_micros() as u64;
        let mut t = Tally { calls: 1, cpu_us, bind_us: self.bind_us, ..Default::default() };
        if self.indirect {
            t.indirect = 1;
        }
        if self.outcome == Outcome::Ran {
            t.groups = self.groups;
        }
        t.outcomes[self.outcome.index()] = 1;
        record(self.this, &t);
    }
}

/// Its program's hash (noted once: the state of its host pipeline changes).
fn label(this: usize) -> String {
    crate::pipeline::builder_hash(this as This)
}

/// The name noted for `this` while it was alive (the watch thread must not
/// look at a pipeline the title may have released); its address if none.
fn known(this: u64) -> String {
    if this == 0 {
        return "none".into();
    }
    let names = NAMES.lock().unwrap_or_else(|e| e.into_inner());
    names.get(&(this as usize)).cloned().unwrap_or_else(|| format!("{this:#x}"))
}

static NAMES: std::sync::LazyLock<Mutex<HashMap<usize, String>>> = std::sync::LazyLock::new(Default::default);

fn record(this: usize, t: &Tally) {
    let frame = crate::frame::current();
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let s = guard.get_or_insert_with(|| State {
        frame,
        frame_start: None,
        this_frame: Tally::default(),
        stages_this_frame: Default::default(),
        frames_seen: 0,
        lines: 0,
        window: HashMap::new(),
        window_frames: 0,
        window_start: Instant::now(),
        all: Tally::default(),
        names: HashMap::new(),
    });
    if frame != s.frame {
        flush_frame(s, frame);
    }
    if s.frame_start.is_none() {
        s.frame_start = Some(Instant::now());
    }
    s.this_frame.add(t);
    s.stages_this_frame.insert(this);
    s.window.entry(this).or_default().add(t);
    s.all.add(t);
    if !s.names.contains_key(&this) {
        s.names.insert(this, label(this));
    }
    if s.window_start.elapsed() >= Duration::from_secs(5) {
        report(s);
    }
}

/// Process memory (MB): private bytes, working set.
fn memory_mb() -> (u64, u64) {
    use windows_sys::Win32::System::ProcessStatus::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS_EX};
    let mut c = PROCESS_MEMORY_COUNTERS_EX { cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32, ..Default::default() };
    // SAFETY: our own process and a sized structure.
    unsafe {
        K32GetProcessMemoryInfo(windows_sys::Win32::System::Threading::GetCurrentProcess(), (&raw mut c).cast(), c.cb)
    };
    // Wine leaves PrivateUsage 0 (run 202134); the commit charge is there.
    ((c.PrivateUsage.max(c.PagefileUsage) >> 20) as u64, (c.WorkingSetSize >> 20) as u64)
}

fn flush_frame(s: &mut State, next: u64) {
    let t = std::mem::take(&mut s.this_frame);
    let stages = s.stages_this_frame.len();
    s.stages_this_frame.clear();
    let since = s.frame_start.map(|f| f.elapsed());
    let frame = s.frame;
    s.frame = next;
    s.frame_start = None;
    if t.calls == 0 {
        return;
    }
    s.frames_seen += 1;
    s.window_frames += 1;
    let dropped = t.calls - t.outcomes[Outcome::Ran.index()];
    let notable = s.frames_seen <= first_frames() || t.cpu_us >= 50_000 || dropped > 0;
    if notable && s.lines < 2000 {
        s.lines += 1;
        let (private, working) = memory_mb();
        tracing::info!(
            frame,
            nth = s.frames_seen,
            stages,
            calls = t.calls,
            indirect = t.indirect,
            ran = t.outcomes[Outcome::Ran.index()],
            groups = t.groups,
            cpu_ms = format_args!("{:.2}", t.cpu_us as f64 / 1e3),
            bind_ms = format_args!("{:.2}", t.bind_us as f64 / 1e3),
            first_to_last_ms = since.map_or(0, |d| d.as_millis() as u64),
            dropped = %t.dropped(),
            private_mb = private,
            working_set_mb = working,
            "structure builder, frame"
        );
    }
}

fn report(s: &mut State) {
    let secs = s.window_start.elapsed().as_secs_f64();
    let frames = s.window_frames.max(1) as f64;
    let mut total = Tally::default();
    for t in s.window.values() {
        total.add(t);
    }
    let (private, working) = memory_mb();
    tracing::info!(
        seconds = format_args!("{secs:.1}"),
        frames = s.window_frames,
        stages = s.window.len(),
        calls_per_frame = format_args!("{:.0}", total.calls as f64 / frames),
        ran_per_frame = format_args!("{:.0}", total.outcomes[Outcome::Ran.index()] as f64 / frames),
        groups_per_frame = format_args!("{:.0}", total.groups as f64 / frames),
        cpu_ms_per_frame = format_args!("{:.1}", total.cpu_us as f64 / 1e3 / frames),
        bind_ms_per_frame = format_args!("{:.1}", total.bind_us as f64 / 1e3 / frames),
        dropped = %total.dropped(),
        rests = RESTS.load(Relaxed),
        private_mb = private,
        working_set_mb = working,
        "structure builder, last seconds"
    );
    let mut by: Vec<(&usize, &Tally)> = s.window.iter().collect();
    by.sort_by_key(|(_, t)| std::cmp::Reverse(t.cpu_us));
    for (this, t) in by.iter().take(12) {
        tracing::info!(
            stage = s.names.get(this).map_or("?", |n| n.as_str()),
            calls_per_frame = format_args!("{:.1}", t.calls as f64 / frames),
            indirect = t.indirect,
            groups_per_frame = format_args!("{:.0}", t.groups as f64 / frames),
            cpu_ms_per_frame = format_args!("{:.2}", t.cpu_us as f64 / 1e3 / frames),
            bind_ms_per_frame = format_args!("{:.2}", t.bind_us as f64 / 1e3 / frames),
            us_per_call = format_args!("{:.0}", t.cpu_us as f64 / t.calls.max(1) as f64),
            dropped = %t.dropped(),
            "structure builder stage"
        );
    }
    s.window.clear();
    s.window_frames = 0;
    s.window_start = Instant::now();
}

/// The builder rests (`crate::pipeline::builder_rests`) because of `this`'s
/// stage, for `why`.
pub(crate) fn rested(this: This, why: &str) {
    if !on() {
        return;
    }
    let n = RESTS.fetch_add(1, Relaxed);
    if n < 500 {
        tracing::warn!(
            frame = crate::frame::current(),
            stage = %crate::pipeline::builder_label(this),
            why,
            rests = n + 1,
            "structure builder rests"
        );
    }
}
