//! `VICTORY_SHARED_CENSUS=1`: a census of the title memory both sides use.
//!
//! On a console the CPU and the GPU read and write one memory. Here each title
//! buffer the card reads has a copy (`shadow`), and the cost of a frame is
//! mostly in keeping the two in step: finding what the title wrote, copying it
//! up, finding what shaders wrote, copying it back, and waiting on either.
//! This counts, for each copy, what was asked, what was moved and how often,
//! so that a zero-copy scheme (title memory the card reads where it is, an
//! upload heap, ReBAR) can be judged against the buffers it would serve before
//! any of it is written.
//!
//! Off by default and works in a release build (no `diagnostics` feature).
//! Every `VICTORY_SHARED_CENSUS_FRAMES` frames (300 by default, ten seconds
//! at 30 fps) it logs one summary line, a line per size class, and the copies
//! that moved the most. It takes a lock for each event it counts, so frame
//! times with it on are not those without; the bytes and counts are.
//!
//! The classes a copy falls in, from its window:
//! - `in_place`: the card already reads title memory itself; nothing moved.
//! - `static`: read by the card, never changed by the title. A copy on the
//!   card is what suits it; zero-copy would only make its reads slower.
//! - `hot`: changed by the title in at least half the frames that read it.
//!   The best case for zero-copy: the moves and the write noticing go away.
//! - `warm`: changed sometimes. Zero-copy helps if it is small.
//! - `gpu_written`: shaders write it. On a split memory this needs a copy back
//!   or reads across the bus by the CPU; it is where the waits are.

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

/// Whether the census is on (`VICTORY_SHARED_CENSUS=1`).
#[inline]
pub(crate) fn on() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| {
        let on = std::env::var("VICTORY_SHARED_CENSUS").is_ok_and(|v| matches!(v.trim(), "1" | "on" | "true"));
        if on {
            tracing::info!(every = window_frames(), "shared-memory census on (VICTORY_SHARED_CENSUS)");
        }
        on
    })
}

fn window_frames() -> u64 {
    static N: std::sync::OnceLock<u64> = std::sync::OnceLock::new();
    *N.get_or_init(|| {
        std::env::var("VICTORY_SHARED_CENSUS_FRAMES")
            .ok()
            .and_then(|v| v.trim().parse::<u64>().ok())
            .filter(|&n| n > 0)
            .unwrap_or(300)
    })
}

/// Frames presented since the census began.
static FRAME: AtomicU64 = AtomicU64::new(0);

/// What one copy did in the window being counted.
#[derive(Default, Clone)]
struct Entry {
    in_place: bool,
    /// Bytes the card asked to read (refreshes), and how many asks.
    asked: u64,
    asks: u32,
    /// Bytes the title had changed, copied up to the card.
    up: u64,
    /// Bytes shaders declared they write, and bytes that came back changed.
    declared: u64,
    back: u64,
    /// Frames in which it was asked, copied up, written by shaders.
    frames_asked: u32,
    frames_up: u32,
    frames_written: u32,
    /// The last frame each of those was counted in (+1; 0: none).
    last: [u64; 3],
}

impl Entry {
    fn mark(&mut self, which: usize, frame: u64) {
        if self.last[which] != frame + 1 {
            self.last[which] = frame + 1;
            match which {
                0 => self.frames_asked += 1,
                1 => self.frames_up += 1,
                _ => self.frames_written += 1,
            }
        }
    }

    fn class(&self) -> &'static str {
        if self.in_place {
            "in_place"
        } else if self.frames_written > 0 {
            "gpu_written"
        } else if self.frames_up == 0 {
            "static"
        } else if self.frames_up * 2 >= self.frames_asked.max(1) {
            "hot"
        } else {
            "warm"
        }
    }
}

/// The copies, by title address and length.
static ENTRIES: Mutex<Option<HashMap<(u64, u64), Entry>>> = Mutex::new(None);

fn with(span: (u64, u64), f: impl FnOnce(&mut Entry, u64)) {
    let frame = FRAME.load(Relaxed);
    let mut all = ENTRIES.lock().unwrap_or_else(|e| e.into_inner());
    f(all.get_or_insert_with(HashMap::new).entry(span).or_default(), frame);
}

/// The card asked to read `len` bytes of the copy of `span`, and `copied` of
/// them had changed and were copied up.
pub(crate) fn refreshed(span: (u64, u64), in_place: bool, len: usize, copied: usize) {
    with(span, |e, frame| {
        e.in_place |= in_place;
        e.asked += len as u64;
        e.asks += 1;
        e.mark(0, frame);
        if copied > 0 {
            e.up += copied as u64;
            e.mark(1, frame);
        }
    });
}

/// Shaders of a list write `len` bytes of the copy of `span`.
pub(crate) fn gpu_writes(span: (u64, u64), in_place: bool, len: u64) {
    with(span, |e, frame| {
        e.in_place |= in_place;
        e.declared += len;
        e.mark(2, frame);
    });
}

/// `written` bytes of what shaders wrote in the copy of `span` differed and
/// were copied back into title memory.
pub(crate) fn came_back(span: (u64, u64), written: usize) {
    if written > 0 {
        with(span, |e, _| e.back += written as u64);
    }
}

/// A frame was presented: every `window_frames` the window is logged and
/// begun again.
pub(crate) fn presented() {
    let frame = FRAME.fetch_add(1, Relaxed) + 1;
    let every = window_frames();
    if frame % every != 0 {
        return;
    }
    let taken = ENTRIES.lock().unwrap_or_else(|e| e.into_inner()).take().unwrap_or_default();
    report(frame, every, &taken);
}

const SIZES: [(&str, u64); 4] = [("<64K", 64 << 10), ("<1M", 1 << 20), ("<16M", 16 << 20), (">=16M", u64::MAX)];
const CLASSES: [&str; 5] = ["in_place", "static", "hot", "warm", "gpu_written"];

fn report(frame: u64, frames: u64, all: &HashMap<(u64, u64), Entry>) {
    let per = |v: u64| v as f64 / frames as f64 / (1 << 20) as f64;
    let mb = |v: u64| v as f64 / (1 << 20) as f64;
    // Both sides use a copy when the card reads it and the title or shaders
    // change it; `static` ones the card alone keeps.
    let shared: Vec<_> = all.iter().filter(|(_, e)| e.frames_up > 0 || e.frames_written > 0).collect();
    let (up, back, declared): (u64, u64, u64) =
        all.values().fold((0, 0, 0), |(u, b, d), e| (u + e.up, b + e.back, d + e.declared));
    tracing::info!(
        frame,
        frames,
        copies = all.len(),
        shared = shared.len(),
        shared_mb = format_args!("{:.1}", mb(shared.iter().map(|((_, len), _)| *len).sum())),
        up_mb_per_frame = format_args!("{:.2}", per(up)),
        back_mb_per_frame = format_args!("{:.2}", per(back)),
        written_mb_per_frame = format_args!("{:.2}", per(declared)),
        "shared-memory census: copies the card read, of them shared (changed by the title or by shaders)"
    );
    for class in CLASSES {
        let of: Vec<_> = all.iter().filter(|(_, e)| e.class() == class).collect();
        if of.is_empty() {
            continue;
        }
        let mut sizes = String::new();
        for (i, (name, below)) in SIZES.iter().enumerate() {
            let above = if i == 0 { 0 } else { SIZES[i - 1].1 };
            let n = of.iter().filter(|((_, len), _)| *len >= above && *len < *below).count();
            if n > 0 {
                sizes.push_str(&format!("{name}:{n} "));
            }
        }
        tracing::info!(
            class,
            copies = of.len(),
            mb = format_args!("{:.1}", mb(of.iter().map(|((_, len), _)| *len).sum())),
            asked_mb_per_frame = format_args!("{:.2}", per(of.iter().map(|(_, e)| e.asked).sum())),
            up_mb_per_frame = format_args!("{:.2}", per(of.iter().map(|(_, e)| e.up).sum())),
            back_mb_per_frame = format_args!("{:.2}", per(of.iter().map(|(_, e)| e.back).sum())),
            sizes = sizes.trim_end(),
            "shared-memory census: class"
        );
    }
    let mut top = shared;
    top.sort_unstable_by_key(|(_, e)| std::cmp::Reverse(e.up + e.back));
    for ((start, len), e) in top.into_iter().take(12) {
        tracing::info!(
            at = format_args!("{start:#x}"),
            kb = len >> 10,
            class = e.class(),
            asked_frames = e.frames_asked,
            changed_frames = e.frames_up,
            written_frames = e.frames_written,
            asks_per_frame = format_args!("{:.1}", e.asks as f64 / frames as f64),
            up_kb_per_frame = format_args!("{:.1}", e.up as f64 / frames as f64 / 1024.0),
            back_kb_per_frame = format_args!("{:.1}", e.back as f64 / frames as f64 / 1024.0),
            "shared-memory census: copy"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classes_follow_what_was_moved() {
        let mut e = Entry::default();
        e.mark(0, 0);
        e.mark(0, 0);
        e.mark(0, 1);
        assert_eq!((e.frames_asked, e.class()), (2, "static"));
        e.mark(1, 1);
        assert_eq!(e.class(), "hot");
        e.mark(0, 2);
        e.mark(0, 3);
        assert_eq!(e.class(), "warm");
        e.mark(2, 3);
        assert_eq!(e.class(), "gpu_written");
        e.in_place = true;
        assert_eq!(e.class(), "in_place");
    }
}
