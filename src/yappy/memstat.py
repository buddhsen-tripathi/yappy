"""Process memory as macOS accounts it ("physical footprint").

RSS misses memory the GPU and Neural Engine use through IOSurface and Metal.
Physical footprint is the number Activity Monitor shows as "Memory", and the
kernel also tracks its lifetime peak. Both come from proc_pid_rusage
(RUSAGE_INFO_V4).
"""

from __future__ import annotations

import ctypes
import os

_U64 = ctypes.c_uint64


class _RusageInfoV4(ctypes.Structure):
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [
        (name, _U64) for name in (
            # v0
            "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins",
            "wired_size", "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime",
            # v1
            "child_user_time", "child_system_time", "child_pkg_idle_wkups", "child_interrupt_wkups",
            "child_pageins", "child_elapsed_abstime",
            # v2
            "diskio_bytesread", "diskio_byteswritten",
            # v3
            "cpu_time_qos_default", "cpu_time_qos_maintenance", "cpu_time_qos_background",
            "cpu_time_qos_utility", "cpu_time_qos_legacy", "cpu_time_qos_user_initiated",
            "cpu_time_qos_user_interactive", "billed_system_time", "serviced_system_time",
            # v4
            "logical_writes", "lifetime_max_phys_footprint", "instructions", "cycles",
            "billed_energy", "serviced_energy", "interval_max_phys_footprint", "runnable_time",
        )
    ]


_libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
_libproc.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(_RusageInfoV4)]
_RUSAGE_INFO_V4 = 4


def _info(pid: int | None = None) -> _RusageInfoV4:
    info = _RusageInfoV4()
    if _libproc.proc_pid_rusage(pid or os.getpid(), _RUSAGE_INFO_V4, ctypes.byref(info)) != 0:
        raise OSError("proc_pid_rusage failed")
    return info


def footprint_mb(pid: int | None = None) -> float:
    return _info(pid).phys_footprint / 1e6


def peak_footprint_mb(pid: int | None = None) -> float:
    return _info(pid).lifetime_max_phys_footprint / 1e6
