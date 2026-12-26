#!/usr/bin/env python3
"""Generate the Vivado filelist for the DCLS fit test.

Expands deps/cva6-safe/src/Flist.cva6 (sv39-filtered: drop sv32-only
entries), substitutes the Makefile variables, expands the nested
hpdcache.Flist, and appends the DCLS block files plus the fit-test
config/top. Output: fpga/build/dcls_fit/dcls_fit_files.txt (one path
per line) and dcls_fit_incdirs.txt (include dirs, one per line).
"""
import os
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
SAFE = os.path.join(ROOT, "deps", "cva6-safe")
CVA6 = os.path.join(SAFE, "cva6")
SRC = os.path.join(SAFE, "src")
HPDCACHE = os.path.join(CVA6, "core", "cache_subsystem", "hpdcache")
FIT = os.path.join(ROOT, "fpga", "axau15", "dcls_fit")
OUTDIR = os.path.join(ROOT, "fpga", "build", "dcls_fit")
os.makedirs(OUTDIR, exist_ok=True)

# Order matters: the TARGET_CFG entry must be replaced before SRC_DIR,
# or it becomes SRC_DIR/<absolute path>.
SUBS = [
    ("${SRC_DIR}/${TARGET_CFG}_config_pkg.sv",
     os.path.join(FIT, "dcls_fit_config_pkg.sv")),
    ("${HPDCACHE_TARGET_CFG}",
     os.path.join(CVA6, "core", "include",
                  "cva6_hpdcache_default_config_pkg.sv")),
    ("${CVA6_REPO_DIR}", CVA6),
    ("${SRC_DIR}", SRC),
    ("${HPDCACHE_DIR}", HPDCACHE),
]

files = []
incdirs = []


def expand(path, seen):
    if path in seen:
        return
    seen.add(path)
    with open(path) as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#") or line.startswith("//"):
                continue
            if line.startswith("+incdir+"):
                d = line[len("+incdir+"):].strip()
                for k, v in SUBS:
                    d = d.replace(k, v)
                if d not in incdirs:
                    incdirs.append(d)
                continue
            if line.startswith("-F"):
                expand(line[2:].strip().replace("${HPDCACHE_DIR}", HPDCACHE), seen)
                continue
            for k, v in SUBS:
                line = line.replace(k, v)
            if "sv32" in os.path.basename(line):
                continue  # sv39 build: drop sv32-only entries
            files.append(line)


expand(os.path.join(SRC, "Flist.cva6"), set())

# DCLS block files not covered by the core Flist, plus the APU/tb
# packages the reference Makefile compiles first.
extra = [
    os.path.join(SAFE, "include", "cva6_safe_dcls_types_pkg.sv"),
    os.path.join(SRC, "ariane.sv"),
    os.path.join(SRC, "dcls_cva6.sv"),
    os.path.join(SRC, "dcls_cva6_block.sv"),
    os.path.join(CVA6, "corev_apu", "tb", "ariane_axi_pkg.sv"),
    os.path.join(CVA6, "corev_apu", "tb", "axi_intf.sv"),
]
# BRAM-backed sram override: appended AFTER the upstream
# common/local/util/sram.sv so its definition wins (Vivado warns
# "overwriting previous definition"). Requires SyncSpRamBeNx64.
extra.append(os.path.join(
    CVA6, "vendor", "pulp-platform", "fpga-support", "rtl",
    "SyncSpRamBeNx64.sv"))
extra.append(os.path.join(FIT, "sram_bram.sv"))
extra.append(os.path.join(FIT, "top_dcls_fit.sv"))
for f in extra:
    if not os.path.exists(f):
        sys.exit(f"MISSING extra file: {f}")
    files.append(f)

missing = [f for f in files if not os.path.exists(f)]
if missing:
    sys.exit(f"MISSING {len(missing)} files, first 5: {missing[:5]}")

with open(os.path.join(OUTDIR, "dcls_fit_files.txt"), "w") as fh:
    fh.write("\n".join(files) + "\n")
with open(os.path.join(OUTDIR, "dcls_fit_incdirs.txt"), "w") as fh:
    fh.write("\n".join(incdirs) + "\n")
print(f"{len(files)} files, {len(incdirs)} include dirs -> {OUTDIR}")
