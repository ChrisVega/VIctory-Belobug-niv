//! Constant buffers of a draw's tables given to the card where the title has
//! them, when they can be as a constant buffer view
//! (`VICTORY_CBV_IN_PLACE=1`, off by default; read in [`on`]).
//!
//! Every constant buffer a draw's tables name is copied at each submission
//! into scratch memory of ours on 256 bytes (`draw.rs`, `defer_constants`),
//! and the slot made a constant buffer view of the copy: some 23,000 a frame
//! of the city in Belobug's measurements, as many steps of the submitting
//! thread. Belobug's renderer port 5 (`VICTORY_PORT_CBV`) has shaders read
//! constant buffers as raw bytes through a raw twin of each slot, so that any
//! one on 16 bytes can be given in place; the twins need view heaps of 2^22
//! slots, which NVIDIA's cap (about 10^6) rules out, so here it does nothing.
//!
//! What is done here instead, with no change to the shaders: a constant
//! buffer in title memory in place (renderer port 1, `VICTORY_PORT_CONSTANTS=1`,
//! `crate::inplace`) whose host address is on 256 bytes, with the view's whole
//! rounded size inside the buffer, gets a constant buffer view of the title's
//! bytes where they are, and nothing is copied. The rest are copied as before.
//! How many were which is counted ([`line`]): the share on 256 bytes decides
//! whether this is worth more than that.
//!
//! What it assumes (as port 5 and port 1 do): what the card reads of a
//! constant buffer at a draw is what the title's CPU wrote before it
//! submitted. Before, the copy taken at submission froze it then; the title
//! writes its constants into a ring it waits on its fences for.

use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

/// Whether a list copies the same constant buffer once (`VICTORY_CBV_SHARE=1`,
/// off by default): a second table of the list naming the same bytes of title
/// memory for the same heap gets the first one's copy, instead of a copy of
/// its own. All of a list's fills are taken when it is submitted, so both
/// copies would hold the same bytes; a list's write of title memory between
/// the two (`HostList::title_written`) starts over. Where the copy is made on
/// the card (`VICTORY_CARD_STEPS`), every slot that shares it is pointed at
/// the card's copy (`card_steps::FillTo::Shared`).
pub(crate) fn share_on() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| crate::switch::on("VICTORY_CBV_SHARE"))
}

/// Since the last line: table constant buffers copied, and given a copy the
/// list had made already, and those bytes.
static SHARE: [AtomicU64; 3] = [const { AtomicU64::new(0) }; 3];

/// A table constant buffer of `size` bytes was copied (`false`) or shared an
/// earlier copy (`true`).
pub(crate) fn shared(hit: bool, size: u32) {
    if hit {
        SHARE[1].fetch_add(1, Relaxed);
        SHARE[2].fetch_add(u64::from(size), Relaxed);
    } else {
        SHARE[0].fetch_add(1, Relaxed);
    }
}

/// Whether table constant buffers in place on 256 bytes are given in place.
pub(crate) fn on() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| crate::switch::on("VICTORY_CBV_IN_PLACE"))
}

/// Since the last line: given in place, their bytes; copied as before because
/// in place but not on 256 bytes, because the view's rounded size runs past
/// the buffer, because not in title memory in place.
static STATS: [AtomicU64; 5] = [const { AtomicU64::new(0) }; 5];

/// What [`try_place`] found.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Placed {
    /// A view of the title's bytes where they are.
    InPlace,
    /// Not on 256 bytes: copied.
    Unaligned,
    /// The view's rounded size runs past the buffer: copied.
    Short,
    /// Not title memory in place: copied.
    NotInPlace,
}

/// The size a constant buffer view of `size` bytes takes (as
/// `descriptor::host::constant_bytes`).
pub(crate) fn view_bytes(size: u32) -> u32 {
    const LARGEST: u32 = 64 << 10;
    size.min(LARGEST).next_multiple_of(256)
}

/// Whether a constant buffer at host address `gpu` with `left` bytes of its
/// buffer from there on can be a constant buffer view of `size` bytes in
/// place.
pub(crate) fn fits(gpu: u64, left: u64, size: u32) -> Placed {
    if !gpu.is_multiple_of(256) {
        return Placed::Unaligned;
    }
    if u64::from(view_bytes(size)) > left {
        return Placed::Short;
    }
    Placed::InPlace
}

/// Counts one table constant buffer of `size` bytes by what was done with it.
pub(crate) fn count(placed: Placed, size: u32) {
    match placed {
        Placed::InPlace => {
            STATS[0].fetch_add(1, Relaxed);
            STATS[1].fetch_add(u64::from(size), Relaxed);
        }
        Placed::Unaligned => {
            STATS[2].fetch_add(1, Relaxed);
        }
        Placed::Short => {
            STATS[3].fetch_add(1, Relaxed);
        }
        Placed::NotInPlace => {
            STATS[4].fetch_add(1, Relaxed);
        }
    }
}

/// The line of every second, while the switch is on.
pub(crate) fn line(frames: f64) {
    if share_on() && frames > 0.0 {
        let [copied, hits, bytes] = SHARE.each_ref().map(|n| n.swap(0, Relaxed));
        if copied + hits > 0 {
            tracing::info!(
                "table constant buffers shared in their list (VICTORY_CBV_SHARE=1) per frame: {:.0} copied, {:.0} given a copy \
                 made already ({:.1} %, {:.2} MB not copied)",
                copied as f64 / frames,
                hits as f64 / frames,
                hits as f64 * 100.0 / (copied + hits) as f64,
                bytes as f64 / frames / 1e6,
            );
        }
    }
    if !on() || frames <= 0.0 {
        return;
    }
    let [placed, bytes, unaligned, short, elsewhere] = STATS.each_ref().map(|n| n.swap(0, Relaxed));
    let all = placed + unaligned + short + elsewhere;
    if all == 0 {
        return;
    }
    tracing::info!(
        "table constant buffers in place (VICTORY_CBV_IN_PLACE=1) per frame: {:.0} given in place ({:.2} MB, {:.1} % of {:.0}), \
         copied as before: {:.0} not on 256 bytes, {:.0} running past their buffer, {:.0} not in title memory in place \
         (VICTORY_PORT_CONSTANTS=1 places it)",
        placed as f64 / frames,
        bytes as f64 / frames / 1e6,
        placed as f64 * 100.0 / all as f64,
        all as f64 / frames,
        unaligned as f64 / frames,
        short as f64 / frames,
        elsewhere as f64 / frames,
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_views_on_256_bytes_that_fit_are_given_in_place() {
        assert_eq!(fits(0x1_0000, 4096, 64), Placed::InPlace);
        assert_eq!(fits(0x1_0010, 4096, 64), Placed::Unaligned);
        // 64 bytes take a view of 256: 255 left is too few, 256 enough.
        assert_eq!(fits(0x1_0000, 255, 64), Placed::Short);
        assert_eq!(fits(0x1_0000, 256, 64), Placed::InPlace);
        assert_eq!(fits(0x1_0000, 512, 257), Placed::InPlace);
        assert_eq!(fits(0x1_0000, 511, 257), Placed::Short);
    }

    #[test]
    fn view_sizes_round_up_to_256_and_stop_at_64_kib() {
        assert_eq!(view_bytes(1), 256);
        assert_eq!(view_bytes(256), 256);
        assert_eq!(view_bytes(257), 512);
        assert_eq!(view_bytes(1 << 20), 64 << 10);
    }
}
