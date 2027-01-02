// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Thread priority for the threads that carry live audio.
//!
//! Such a thread does a little work every 20 ms or so, and the listener hears
//! a dropout when a busy machine holds it up. Only macOS lets an ordinary
//! program ask to run ahead of other work, so elsewhere these functions do
//! nothing.

/// Run the calling thread ahead of ordinary work: on macOS, raise it to the
/// `QOS_CLASS_USER_INTERACTIVE` class. Call it once, first thing in the
/// thread. Threads it later spawns do not get the class from it.
///
/// This is not Mach real-time scheduling, which the kernel takes away from a
/// thread that overruns, as one that takes locks or runs a vocoder can.
///
/// A refusal is logged at debug level and the thread carries on at ordinary
/// priority.
pub fn raise_to_audio_priority() {
    #[cfg(target_os = "macos")]
    {
        // SAFETY: takes no pointer, and changes only the calling thread.
        let code = unsafe {
            libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_USER_INTERACTIVE, 0)
        };
        if code != 0 {
            tracing::debug!(code, "no audio priority for this thread");
        }
    }
}

/// Whether the calling thread has the class [`raise_to_audio_priority`] asks
/// for, for tests of the threads that call it. Always false off macOS.
#[must_use]
pub fn runs_at_audio_priority() -> bool {
    #[cfg(target_os = "macos")]
    {
        let mut class = libc::qos_class_t::QOS_CLASS_UNSPECIFIED;
        let mut relative = 0;
        // SAFETY: both pointers are to live locals of the right types, and
        // `pthread_self` names the calling thread.
        let code = unsafe {
            libc::pthread_get_qos_class_np(libc::pthread_self(), &raw mut class, &raw mut relative)
        };
        code == 0 && class as u32 == libc::qos_class_t::QOS_CLASS_USER_INTERACTIVE as u32
    }
    #[cfg(not(target_os = "macos"))]
    {
        false
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;

    #[test]
    fn raises_the_calling_thread_and_no_other() {
        std::thread::spawn(|| {
            assert!(!runs_at_audio_priority(), "already raised");
            raise_to_audio_priority();
            assert!(runs_at_audio_priority(), "not raised");
            let child = std::thread::spawn(runs_at_audio_priority);
            assert!(!child.join().expect("child"), "a child inherited it");
        })
        .join()
        .expect("thread");
    }
}
