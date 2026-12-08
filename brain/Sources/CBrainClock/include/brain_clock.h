#ifndef BRAIN_CLOCK_H
#define BRAIN_CLOCK_H

/// The kernel's estimate of the system clock's maximum error, in microseconds (`struct timex`
/// `maxerror`), read with `adjtimex` without changing anything (`modes = 0`, which needs no
/// privilege). systemd's `ntp_synced()` (what `timedatectl show -p NTPSynchronized` reports)
/// treats the clock as synchronized when this is below 16 s.
///
/// Returns -1 when the call fails (for example a seccomp policy refuses it) or the platform has
/// no `adjtimex` (Darwin, used only for development).
long brain_clock_max_error_us(void);

#endif
