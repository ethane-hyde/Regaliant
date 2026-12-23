//! The title's job workers when they find nothing to run (PPSA01341
//! 01.007.000). BPE's job system keeps jobs whose conditions do not hold yet
//! in its queues: a worker's take (eboot+0x83b880) claims such a job, tests
//! it and puts it back, which raises every eligible worker's job counters
//! again, so the workers' wait for work (eboot+0x83b640) returns at once and
//! they take again. On a console the title has its cores to itself; here its
//! 13 workers keep ~12.9 logical CPUs busy at the courtyard gate, 85% of it
//! in those takes and 1% in the wait (guest profile, FINDINGS.md
//! 2026-10-21), beside the GPU front end's threads and the title's own audio
//! jobs.
//!
//! With `tune job_idle <us>` (0: off, the title's own polling), a worker that
//! found nothing to run for that long (failed takes, or polling in the wait)
//! sleeps `tune job_sleep` us before each further look (~0.5 ms here: the
//! timer's granularity), except one such worker, the watcher, which keeps
//! looking without sleeps for up to `tune job_watch` us (0: no watcher; jobs
//! carry masks of the workers that may run them, so the watch rotates): work
//! that arrives is taken at once, and the sleepers add hands within a sleep.
//! Three hooks
//! (`titlefix`): `take_hook` at the end of a take's pass over one queue (the
//! last queue's end is a failed take), `wait_hook` where the wait's scan
//! found nothing, `run_hook` where the worker runs a job (it is busy again).
//!
//! The native line's wakes (`DS_JOB_WAKE`, NATIVE-FINDINGS.md 2026-12-07): a
//! sleeping worker is woken when work may have come instead of one worker
//! watching. A worker that starts a job wakes one sleeper (the jobs a job's
//! end made runnable, or a burst, are taken by more hands at once, each taking
//! one waking the next), and so does the GPU's label landing in guest memory
//! (`cp::native_guest_write`, the jobs waiting on it). The watcher kept one
//! worker looking without sleeps at all times: with the wakes instead the
//! workers use 82 ms of CPU a flip against 100 (six pairs of walks on a 6-core
//! PC's 12 logical CPUs), the rates the same (40.2 flips a second either way);
//! without the watcher and without wakes, the arrivals' window ran 4-6% slower.
//! Wakes at the title's job pushes and a short watch after a job were tried
//! and not kept (NATIVE-TRIED.md 2026-12-07).
//!
//! Naps (`tune job_nap`, 2026-12-19): all but `tune job_sentinels` of the sleeping workers sleep
//! 2 ms, not 200 us, as their looks slow the workers with jobs; with them the wakes at a push
//! pay (`tune job_push_wake`, `push_hook`).

use std::cell::Cell;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::OnceLock;

/// The three hooks are in place (`titlefix::apply`).
static READY: AtomicBool = AtomicBool::new(false);
/// A worker is the watcher.
static WATCHED: AtomicBool = AtomicBool::new(false);
/// [sleeps, ns asleep, watcher changes, failed takes, jobs run after a
/// sleep, jobs run, the workers' own cycles in streaks that ended in a job
/// (`DS_IDLE_CENSUS=1`: polling, watching and the sleeps' overhead), wakes
/// sent at a job's run, at a label, sleeps ended by a wake, and wakes left
/// out while a worker was looking (`wake_idle`)].
/// [11]: wakes sent at a job's push or release (`push_hook`).
static STATS: [AtomicU64; 12] = [const { AtomicU64::new(0) }; 12];

/// The workers asleep for `job_sleep` at a time, while the others nap (`tune job_nap`).
static SENTINELS: AtomicU64 = AtomicU64::new(0);

/// How long this worker sleeps, in us, and whether as a sentinel (given back as it wakes).
fn sleep_length(short: u64, nap: u64, sentinels: u64) -> (u64, bool) {
    if nap <= short {
        return (short, false);
    }
    if SENTINELS.fetch_add(1, Ordering::AcqRel) < sentinels {
        return (short, true);
    }
    SENTINELS.fetch_sub(1, Ordering::AcqRel);
    (nap, false)
}

/// A job about to go into its queue, pushed or freed by a counter (`tune job_push_wake`): a
/// sleeping worker woken for it. The pusher often runs on for long, and with the workers napping
/// nobody would look.
pub extern "sysv64" fn push_hook(_: *const u64, _: u32) {
    if crate::gpu::tune::job_push_wake() && ASLEEP.load(Ordering::Relaxed) != 0 && wake_wanted() {
        wake_one(11);
    }
}

/// The workers looking for work, awake: in a streak without work that has not
/// slept yet (its first `job_idle` us).
static LOOKING: AtomicU32 = AtomicU32::new(0);

/// No sleeper woken while a worker is looking (it takes what came itself):
/// ~15% fewer wakes, the title's job workers ~2-3 of ~82 ms a flip less, the
/// rates the same (NATIVE-FINDINGS.md 2026-12-07). `DS_JOB_WAKE_IDLE=0`:
/// every wake sent.
fn wake_idle() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| std::env::var("DS_JOB_WAKE_IDLE").ok().as_deref() != Some("0"))
}

/// A wake asked for: left out while a worker is looking (`wake_idle`).
fn wake_wanted() -> bool {
    if wake_idle() && LOOKING.load(Ordering::Relaxed) != 0 {
        STATS[10].fetch_add(1, Ordering::Relaxed);
        return false;
    }
    true
}

/// `DS_JOB_WAKE`: 2 (the default) sleepers woken at a job's run and at the
/// GPU's labels, 1 at a job's run only, 0 none (the watcher's alone).
fn wake_mode() -> u32 {
    static M: OnceLock<u32> = OnceLock::new();
    *M.get_or_init(|| std::env::var("DS_JOB_WAKE").ok().and_then(|v| v.trim().parse().ok()).unwrap_or(2))
}

/// The workers asleep in `nothing_found`, a bit each by slot, each slot's
/// event, and the slots given out.
static ASLEEP: AtomicU64 = AtomicU64::new(0);
static WAKERS: [OnceLock<crate::thread::Waker>; 64] = [const { OnceLock::new() }; 64];
static SLOTS: AtomicU32 = AtomicU32::new(0);

thread_local! {
    /// This worker's slot (u32::MAX: none yet; 64: none left).
    static SLOT: Cell<u32> = const { Cell::new(u32::MAX) };
}

/// This worker's slot and its event, given out at its first sleep.
fn my_slot() -> Option<u32> {
    let mut s = SLOT.with(Cell::get);
    if s == u32::MAX {
        let n = SLOTS.fetch_add(1, Ordering::Relaxed);
        s = if n < 64 {
            let _ = WAKERS[n as usize].set(crate::thread::Waker::new());
            n
        } else {
            64
        };
        SLOT.with(|c| c.set(s));
    }
    (s < 64).then_some(s)
}

/// One sleeping worker woken (the lowest slot asleep), if any sleeps; `why`
/// the stat it counts in.
fn wake_one(why: usize) {
    let mut a = ASLEEP.load(Ordering::Acquire);
    while a != 0 {
        let b = a.trailing_zeros();
        match ASLEEP.compare_exchange_weak(a, a & !(1u64 << b), Ordering::AcqRel, Ordering::Acquire) {
            Ok(_) => {
                if let Some(w) = WAKERS[b as usize].get() {
                    w.wake();
                }
                STATS[why].fetch_add(1, Ordering::Relaxed);
                return;
            }
            Err(x) => a = x,
        }
    }
}

/// The GPU's results landed in guest memory (a label, `cp::native_guest_write`):
/// a job waiting on them may run now.
pub fn wake_label() {
    if wake_mode() >= 2 && ASLEEP.load(Ordering::Relaxed) != 0 && wake_wanted() {
        wake_one(8);
    }
}

/// The jobs' trace (`jobtrace on`, diagnosis): (the log's clock in us, the worker's thread, the
/// job's function or 0 as the worker finds nothing more to run, the job with bit 0 set where it
/// goes on after a wait). `jobtrace off` writes it to the run's jobtrace.txt, for
/// `scripts/title-jobs.py`.
static TRACING: AtomicBool = AtomicBool::new(false);
static TRACE: parking_lot::Mutex<Vec<(f64, u32, u64, u64)>> = parking_lot::Mutex::new(Vec::new());

fn trace(function: u64, job: u64) {
    let e = (crate::log::elapsed_ms() * 1000.0, unsafe { windows_sys::Win32::System::Threading::GetCurrentThreadId() }, function, job);
    TRACE.lock().push(e);
}

/// The function of the job at `job` (its method pointer pairs at +8/+10h or +48h/+50h, an odd
/// one an offset in the object's method table) and whether it goes on after a wait (+158h its
/// fiber).
unsafe fn job_function(job: u64) -> (u64, bool) {
    let at = |o: u64| unsafe { ((job + o) as *const u64).read_volatile() };
    let (mut object, mut f) = if at(8) | at(0x10) != 0 { (at(8).wrapping_add(at(0x18)), at(0x10)) } else { (at(0x48).wrapping_add(at(0x58)), at(0x50)) };
    if f & 1 != 0 && crate::mem::readable(object, 8) {
        object = unsafe { (object as *const u64).read_volatile() }.wrapping_add(f - 1);
        if crate::mem::readable(object, 8) {
            f = unsafe { (object as *const u64).read_volatile() };
        }
    }
    (f, at(0x158) != 0)
}

/// The control command `jobtrace on|off`.
pub fn trace_control(on: bool) -> Result<(), String> {
    if on {
        TRACE.lock().clear();
        TRACING.store(true, Ordering::Release);
        return Ok(());
    }
    TRACING.store(false, Ordering::Release);
    let events = std::mem::take(&mut *TRACE.lock());
    let dir = crate::run_dir().ok_or("no run folder")?;
    let mut s = String::with_capacity(events.len() * 48);
    for (t, tid, f, job) in &events {
        let name = if *f == 0 { "-".to_string() } else { crate::loader::describe_addr(*f) };
        s.push_str(&format!("{t:.1}\t{tid}\t{name}\t{job:x}\n"));
    }
    std::fs::write(dir.join("jobtrace.txt"), s).map_err(|e| e.to_string())?;
    crate::info!("jobtrace: {} events written", events.len());
    Ok(())
}

/// A worker's streak without work.
#[derive(Clone, Copy, Default)]
struct Streak {
    /// Its start (TSC; 0: no streak).
    since: u64,
    /// When this worker became the watcher (TSC; 0: it is not).
    watching: u64,
    /// It slept in this streak.
    slept: bool,
    /// Its own cycles at the streak's start (`DS_IDLE_CENSUS=1`).
    cycles: u64,
}

thread_local! {
    static STREAK: Cell<Streak> = const { Cell::new(Streak { since: 0, watching: 0, slept: false, cycles: 0 }) };
}

/// The hooks that wake a napping worker are in place too (`push_hook`).
static NAPS: AtomicBool = AtomicBool::new(false);

/// Called once they are installed.
pub fn enable_naps() {
    NAPS.store(true, Ordering::Release);
}

/// How long the workers past the sentinels nap, in us (`tune job_nap`); 0 where nothing would wake
/// them: no slot left for the worker, a hook not installed, `DS_JOB_PUSH_WAKE=0` or `DS_JOB_WAKE=0`.
fn nap() -> u64 {
    if NAPS.load(Ordering::Relaxed) && crate::gpu::tune::job_push_wake() && wake_mode() > 0 {
        crate::gpu::tune::job_nap()
    } else {
        0
    }
}

/// Called once the hooks are installed.
pub fn enable() {
    READY.store(true, Ordering::Release);
}

fn ticks_per_us() -> u64 {
    static T: AtomicU64 = AtomicU64::new(0);
    let t = T.load(Ordering::Relaxed);
    if t != 0 {
        return t;
    }
    let t = (crate::hle::kernel::time::tsc_hz() / 1_000_000).max(1);
    T.store(t, Ordering::Relaxed);
    t
}

/// This worker found nothing to run: starts its streak, or once the streak
/// is `job_idle` us old sleeps (or watches).
fn nothing_found() {
    let budget = crate::gpu::tune::job_idle();
    if budget == 0 || !READY.load(Ordering::Relaxed) {
        return;
    }
    let now = unsafe { core::arch::x86_64::_rdtsc() };
    let mut st = STREAK.with(Cell::get);
    if st.since == 0 {
        st.since = now;
        LOOKING.fetch_add(1, Ordering::Relaxed);
        if TRACING.load(Ordering::Relaxed) {
            trace(0, 0);
        }
        if crate::gpu::threadcpu::idle_census() {
            st.cycles = crate::gpu::threadcpu::own_cycles();
        }
        STREAK.with(|c| c.set(st));
        return;
    }
    let tpu = ticks_per_us();
    let watch = crate::gpu::tune::job_watch();
    if st.watching != 0 {
        if now.wrapping_sub(st.watching) < watch * tpu {
            return;
        }
        // Its watch is over: it sleeps, and the next idle worker to look
        // takes the watch (this one too after its sleep).
        WATCHED.store(false, Ordering::Release);
        st.watching = 0;
        STREAK.with(|c| c.set(st));
    } else if now.wrapping_sub(st.since) < budget * tpu {
        return;
    } else if watch != 0 && WATCHED.compare_exchange(false, true, Ordering::AcqRel, Ordering::Relaxed).is_ok() {
        st.watching = now;
        STREAK.with(|c| c.set(st));
        STATS[2].fetch_add(1, Ordering::Relaxed);
        return;
    }
    if !st.slept {
        LOOKING.fetch_sub(1, Ordering::Relaxed);
    }
    let t = std::time::Instant::now();
    let (us, sentinel) = sleep_length(crate::gpu::tune::job_sleep().max(1), if my_slot().is_some() { nap() } else { 0 }, crate::gpu::tune::job_sentinels());
    let d = std::time::Duration::from_micros(us);
    match my_slot().filter(|_| wake_mode() > 0) {
        Some(s) => {
            ASLEEP.fetch_or(1u64 << s, Ordering::AcqRel);
            let woken = WAKERS[s as usize].get().is_some_and(|w| crate::thread::sleep_or_wake(d, w));
            ASLEEP.fetch_and(!(1u64 << s), Ordering::AcqRel);
            if woken {
                STATS[9].fetch_add(1, Ordering::Relaxed);
            }
        }
        None => crate::thread::short_sleep(d),
    }
    if sentinel {
        SENTINELS.fetch_sub(1, Ordering::AcqRel);
    }
    STATS[0].fetch_add(1, Ordering::Relaxed);
    STATS[1].fetch_add(t.elapsed().as_nanos() as u64, Ordering::Relaxed);
    if !st.slept {
        st.slept = true;
        STREAK.with(|c| c.set(st));
    }
}

/// The end of a take's pass over one queue (r15: the queue, [rbp-0A0h]: the
/// end of the queues): after the last one the take failed.
pub extern "sysv64" fn take_hook(regs: *const u64, _: u32) {
    if crate::gpu::tune::job_idle() == 0 {
        return;
    }
    let r = unsafe { std::slice::from_raw_parts(regs, 16) };
    let end = unsafe { ((r[5] - 0xA0) as *const u64).read() };
    if r[15].wrapping_add(0x9220) == end {
        STATS[3].fetch_add(1, Ordering::Relaxed);
        nothing_found();
    }
}

/// The wait's scan found no work for this worker.
pub extern "sysv64" fn wait_hook(_: *const u64, _: u32) {
    nothing_found();
}

/// The worker runs a job (r15): its streak ends (a watcher stops watching).
pub extern "sysv64" fn run_hook(regs: *const u64, _: u32) {
    if TRACING.load(Ordering::Relaxed) {
        let job = unsafe { regs.add(15).read() };
        let (f, resumed) = unsafe { job_function(job) };
        trace(f.max(1), job | resumed as u64);
    }
    crate::placement::note(&|| crate::log::thread_name());
    if crate::gpu::tune::job_idle() != 0 {
        STATS[5].fetch_add(1, Ordering::Relaxed);
        if wake_mode() > 0 && ASLEEP.load(Ordering::Relaxed) != 0 && wake_wanted() {
            wake_one(7);
        }
    }
    let st = STREAK.with(Cell::get);
    if st.since == 0 && st.watching == 0 {
        return;
    }
    if st.since != 0 && !st.slept {
        LOOKING.fetch_sub(1, Ordering::Relaxed);
    }
    if st.watching != 0 {
        WATCHED.store(false, Ordering::Release);
    }
    if st.slept {
        STATS[4].fetch_add(1, Ordering::Relaxed);
    }
    if st.since != 0 && crate::gpu::threadcpu::idle_census() {
        STATS[6].fetch_add(crate::gpu::threadcpu::own_cycles().wrapping_sub(st.cycles), Ordering::Relaxed);
    }
    STREAK.with(|c| c.set(Streak::default()));
}

/// For the status report.
pub fn status() -> String {
    if !READY.load(Ordering::Relaxed) {
        return String::new();
    }
    let v: Vec<u64> = STATS.iter().map(|c| c.load(Ordering::Relaxed)).collect();
    let census = if crate::gpu::threadcpu::idle_census() { format!(", {:.1} s of their CPU in streaks without work", crate::gpu::threadcpu::ms(v[6]) / 1000.0) } else { String::new() };
    format!(
        "    idle job workers (`tune job_idle` {} us, `job_sleep` {} us, `job_watch` {} us, `DS_JOB_WAKE` {}): {} failed takes, {} sleeps ({:.1} s asleep, {} ended by a wake), {} jobs run ({} after a sleep), {} watches, wakes sent {} at a job's run and {} at a label, {} at a push, {} left out while a worker looked{census}\n",
        crate::gpu::tune::job_idle(),
        crate::gpu::tune::job_sleep(),
        crate::gpu::tune::job_watch(),
        wake_mode(),
        v[3],
        v[0],
        v[1] as f64 / 1e9,
        v[9],
        v[5],
        v[4],
        v[2],
        v[7],
        v[8],
        v[11],
        v[10]
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_sentinels_sleep_short() {
        assert_eq!(sleep_length(200, 0, 1), (200, false));
        assert_eq!(sleep_length(200, 10_000, 1), (200, true));
        assert_eq!(sleep_length(200, 10_000, 1), (10_000, false));
        // (The sentinel awake again: the next to sleep takes its place.)
        SENTINELS.fetch_sub(1, Ordering::AcqRel);
        assert_eq!(sleep_length(200, 10_000, 1), (200, true));
        SENTINELS.fetch_sub(1, Ordering::AcqRel);
    }
}
