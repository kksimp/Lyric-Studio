"""Memory guard: run a command and kill it if its memory footprint passes a limit.

macOS lets a process grow far past physical RAM by compressing and swapping,
which is what froze the first run. Footprint here is the kernel's
phys_footprint (what Activity Monitor shows as "Memory"), which counts
compressed and swapped pages, so a process can't hide its growth in swap.

usage: python3 guard.py [--limit-gb 7] [--log file] -- cmd args...
"""
import ctypes, ctypes.util, os, signal, subprocess, sys, time

libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)

class RUsageInfoV2(ctypes.Structure):
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "ri_user_time", "ri_system_time", "ri_pkg_idle_wkups", "ri_interrupt_wkups",
        "ri_pageins", "ri_wired_size", "ri_resident_size", "ri_phys_footprint",
        "ri_proc_start_abstime", "ri_proc_exit_abstime", "ri_child_user_time",
        "ri_child_system_time", "ri_child_pkg_idle_wkups", "ri_child_interrupt_wkups",
        "ri_child_pageins", "ri_child_elapsed_abstime", "ri_diskio_bytesread",
        "ri_diskio_byteswritten")]

def footprint(pid):
    ri = RUsageInfoV2()
    if libc.proc_pid_rusage(pid, 2, ctypes.byref(ri)) != 0:
        return None
    return ri.ri_phys_footprint

def swap_used_mb():
    out = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout
    return float(out.split("used = ")[1].split("M")[0])

def main():
    args = sys.argv[1:]
    limit_gb, log = 7.0, None
    while args and args[0] != "--":
        if args[0] == "--limit-gb": limit_gb = float(args[1]); args = args[2:]
        elif args[0] == "--log": log = args[1]; args = args[2:]
        else: sys.exit(f"unknown arg {args[0]}")
    cmd = args[1:]
    limit = int(limit_gb * 1024**3)
    lf = open(log, "w") if log else sys.stderr
    swap0 = swap_used_mb()
    proc = subprocess.Popen(cmd)
    peak, peak_swap, killed = 0, swap0, False
    while proc.poll() is None:
        fp = footprint(proc.pid) or 0
        sw = swap_used_mb()
        peak, peak_swap = max(peak, fp), max(peak_swap, sw)
        print(f"{time.strftime('%T')} footprint={fp/1024**3:.2f}G swap_used={sw:.0f}M", file=lf, flush=True)
        if fp > limit:
            print(f"GUARD: footprint {fp/1024**3:.2f}G > limit {limit_gb}G, killing pid {proc.pid}", file=lf, flush=True)
            print(f"GUARD: footprint {fp/1024**3:.2f}G > limit {limit_gb}G, killing", file=sys.stderr, flush=True)
            proc.send_signal(signal.SIGTERM)
            try: proc.wait(5)
            except subprocess.TimeoutExpired: proc.kill()
            killed = True
            break
        time.sleep(0.5)
    rc = proc.wait()
    summary = (f"GUARD SUMMARY rc={rc} killed={killed} peak_footprint={peak/1024**3:.2f}G "
               f"limit={limit_gb}G swap_before={swap0:.0f}M swap_peak={peak_swap:.0f}M swap_after={swap_used_mb():.0f}M")
    print(summary, file=lf, flush=True); print(summary, file=sys.stderr, flush=True)
    sys.exit(137 if killed else rc)

if __name__ == "__main__":
    main()
