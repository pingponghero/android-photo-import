#!/usr/bin/env python3
"""
Copy the S23 camera roll into  DEST/<YYYY>/[<M>] <Month>/  over adb.

Safe to kill (Ctrl-C, cable yank, crash) and re-run at any point:
  - files are pulled into a staging dir first, size-verified, then moved
    into place with an atomic rename, so a final-path file is always complete
  - files already present at the target with the right size are skipped
  - the staging dir is wiped at the start of every run

Nothing is deleted from the phone.
"""
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

# ---- config -----------------------------------------------------------------
SRC = "/sdcard/DCIM/Camera"
DEST = Path.home() / "Pictures" / "Photos"   # folder that contains 2025/, 2026/, ...
BATCH = 40                                   # files per adb pull call

MONTHS = ["January", "February", "March", "April", "May", "June", "July",
          "August", "September", "October", "November", "December"]


def month_dir(year: str, month: int) -> Path:
    # e.g. DEST/2025/[7] July  -- change this line if your naming differs
    return DEST / year / f"[{month}] {MONTHS[month - 1]}"
# -----------------------------------------------------------------------------

NAME_RE = re.compile(r"^(\d{4})(\d{2})\d{2}")   # 20250720_143022.jpg -> 2025, 07


def adb(*args, **kw):
    return subprocess.run(["adb", *args], check=True, **kw)


def remote_files():
    """Yield (size, full_path) for every regular file in SRC, in one adb call."""
    cmd = f"find '{SRC}' -maxdepth 1 -type f -exec stat -c '%s %n' {{}} +"
    out = adb("shell", cmd, capture_output=True, text=True).stdout
    for line in out.splitlines():
        line = line.rstrip("\r")
        if line:
            size, path = line.split(" ", 1)
            yield int(size), path


def fmt_eta(seconds: float) -> str:
    m, s = divmod(int(seconds), 60)
    h, m = divmod(m, 60)
    return f"{h}h{m:02d}m" if h else f"{m}m{s:02d}s"


def main():
    if shutil.which("adb") is None:
        sys.exit("adb not found -- brew install android-platform-tools")

    staging = DEST / ".adb-staging"
    shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True)

    print("Listing phone…", flush=True)
    todo, unmatched, conflicts, skipped = [], [], [], 0
    for size, path in remote_files():
        name = path.rsplit("/", 1)[-1]
        m = NAME_RE.match(name)
        if not m or not 1 <= int(m.group(2)) <= 12:
            unmatched.append(name)
            continue
        target = month_dir(m.group(1), int(m.group(2))) / name
        if target.exists():
            if target.stat().st_size == size:
                skipped += 1
            else:
                conflicts.append(target)   # never overwrite; report instead
            continue
        todo.append((path, size, target))

    total = len(todo)
    total_bytes = sum(s for _, s, _ in todo)
    print(f"{skipped} already synced, {total} to copy ({total_bytes / 1e9:.2f} GB), "
          f"{len(unmatched)} unrecognized names, {len(conflicts)} conflicts")

    done = done_bytes = 0
    t0 = time.time()
    try:
        for i in range(0, total, BATCH):
            batch = todo[i:i + BATCH]
            adb("pull", "-a", *[p for p, _, _ in batch], f"{staging}/",
                stdout=subprocess.DEVNULL)
            for _, size, target in batch:
                tmp = staging / target.name
                if not tmp.exists() or tmp.stat().st_size != size:
                    raise RuntimeError(f"size mismatch on {target.name}")
                target.parent.mkdir(parents=True, exist_ok=True)
                os.replace(tmp, target)    # atomic on same volume
                done += 1
                done_bytes += size

            elapsed = time.time() - t0
            rate = done_bytes / elapsed if elapsed else 0
            eta = (total_bytes - done_bytes) / rate if rate else 0
            print(f"\r{done}/{total} ({100 * done / total:5.1f}%)  "
                  f"{done_bytes / 1e9:.2f}/{total_bytes / 1e9:.2f} GB  "
                  f"{rate / 1e6:5.1f} MB/s  ETA {fmt_eta(eta)}   ",
                  end="", flush=True)
    except (KeyboardInterrupt, subprocess.CalledProcessError, RuntimeError) as e:
        print(f"\nStopped after {done} files ({e or 'interrupted'}). "
              f"Re-run to resume.")
        sys.exit(1)
    finally:
        shutil.rmtree(staging, ignore_errors=True)

    print(f"\nDone: {done} copied in {fmt_eta(time.time() - t0)}.")
    if unmatched:
        print(f"\nSkipped {len(unmatched)} files without a YYYYMMDD prefix, e.g.:")
        for n in unmatched[:10]:
            print("  ", n)
    if conflicts:
        print(f"\n{len(conflicts)} targets exist with a different size (left alone):")
        for c in conflicts[:10]:
            print("  ", c)


if __name__ == "__main__":
    main()
