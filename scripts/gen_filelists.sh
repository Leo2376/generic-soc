#!/bin/bash
# Generate dependency-ordered file lists for the generic SoC.
#
# Produces build/all_files.txt (simulation + synthesis) and
# build/all_files_synth.txt (synthesis: behavioral sim helpers removed).
#
# IP set strategy (single namespace for the whole SoC):
#   - serial_link's own dependency checkouts provide axi (0.39),
#     common_cells, apb, axi_stream, tech_cells, common_verification.
#   - CVA6's vendored/bender axi + common_cells copies are NOT compiled
#     (duplicate packages/modules); CVA6 core only needs axi_pkg typedefs,
#     which are identical in axi 0.39.
#   - hpdcache comes from CVA6's submodule, with the FPGA SRAM
#     implementations from pd/synth replacing the behavioral ones.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CVA6="$ROOT/deps/cva6"
SL="$ROOT/deps/serial_link"
SLB="$SL/.bender/git/checkouts"
OUT="$ROOT/build"
mkdir -p "$OUT"

BENDER="${BENDER:-$HOME/.local/bin/bender}"

CVA6_SLV_AXI="axi-f14341c32cf56c49"          # cva6's axi checkout -> dropped
CVA6_SLV_CC="common_cells-7e395bb92335c3c4"  # cva6's common_cells -> dropped

ALL="$OUT/all_files.txt"
: > "$ALL"

# ---------------------------------------------------------------- helper
add() { # add <file>... (idempotent: skips files already listed)
    for f in "$@"; do
        if [ -f "$f" ]; then
            grep -qxF "$f" "$ALL" || echo "$f" >> "$ALL"
        else
            echo "MISSING: $f" >&2
            exit 1
        fi
    done
}

# ------------------------------------------------ 1+2. serial_link
# dependency-ordered, curated by bender (respects Bender.yml targets).
# Skips rand_id_queue / rand_verif (behavioral, synthesis-hostile).
(cd "$SL" && "$BENDER" script flist-plus -t synthesis 2>/dev/null \
    | grep -v "^+\|TARGET_FLIST\|TARGET_SYNTHESIS" \
    | grep -v "rand_id_queue\|rand_verif\|/axi_lite_to_apb.sv") > "$ALL"

# common_verification (sim helpers, used by the testbench)
add "$SLB/common_verification-8baf09dc453918da/src/clk_rst_gen.sv"
add "$SLB/common_verification-8baf09dc453918da/src/rand_id_queue.sv"

# ------------------------------------------------ 3. CVA6 core
# package order: obi_pkg and config_pkg must come before our config, which
# must come before ariane_axi_pkg, which must come before the core files.
add "$CVA6/vendor/pulp-platform/obi/src/obi_pkg.sv"
add "$CVA6/core/include/config_pkg.sv"
add "$ROOT/rtl/cva6_cfg/generic_soc_cfg.sv"
# remaining core packages (aes_pkg, triggers_pkg)
for f in "$CVA6"/core/include/aes_pkg.sv "$CVA6"/core/include/triggers_pkg.sv; do add "$f"; done
# corev_apu AXI package used by the ariane wrapper
add "$CVA6/corev_apu/tb/ariane_axi_pkg.sv"

# take CVA6's bender filelist and drop its axi/common_cells checkouts and
# the behavioral-only pieces; keep the rest in dependency order
CVA6_FLIST="$(cd "$CVA6" && "$BENDER" script flist-plus -t fpga_linux_cv64a6 2>/dev/null \
    | grep -v "^+" | grep -v "axi-${CVA6_SLV_AXI#axi-}" \
    | grep -v "$CVA6_SLV_CC" \
    | grep -v "instr_tracer\|tracer_pkg")"
while IFS= read -r f; do
    [ -z "$f" ] && continue
    case "$f" in
        */config/target/*) continue ;;  # our config replaces it
        */core/include/config_pkg.sv) continue ;;  # added explicitly above
        */tech_cells_generic-*/deprecated/pad_functional.sv) continue ;; # pmos primitives, unused on FPGA
        */.bender/git/checkouts/tech_cells_generic-*/src/rtl/tc_sram*.sv) continue ;;
        */.bender/git/checkouts/common_verification-*) continue ;;
        *) add "$f" ;;
    esac
done <<< "$CVA6_FLIST"

# hpdcache (submodule) + FPGA SRAM implementations
HPD="$CVA6/core/cache_subsystem/hpdcache"
# files missing from Bender.yml (upstream lists them only in Flist.cva6)
add "$CVA6/core/include/dummy_l15_pkg.sv"  # l15 stub needed by hpdcache_to_l15
add "$CVA6/core/cva6_pipeline.sv"
# everything else in core/*.sv that Bender.yml does not list (pmp_data_if,
# cvxif drivers, aes, ...) - idempotent add() keeps it duplicate-free
for f in "$CVA6"/core/*.sv; do add "$f"; done
for f in "$CVA6"/core/pmp/src/*.sv; do add "$f"; done
# hpdcache package before the CVA6 hpdcache adapters that use its types
add "$HPD/rtl/src/hpdcache_pkg.sv"
add "$HPD/rtl/src/hwpf_stride/hwpf_stride_pkg.sv"  # hw prefetcher types
for f in "$HPD"/rtl/src/hwpf_stride/*.sv; do add "$f"; done
for f in "$CVA6"/core/cache_subsystem/cva6_*.sv; do add "$f"; done
for f in "$HPD"/rtl/src/utils/*.sv; do add "$f"; done
for f in "$HPD"/rtl/src/common/*.sv; do add "$f"; done
for f in "$HPD"/rtl/src/*.sv; do add "$f"; done
# FPGA SRAM macros replace the behavioral ones (same module names)
add "$CVA6/pd/synth/hpdcache_sram_1rw_00000006_0000001c_00000040_00000001.sv"
add "$CVA6/pd/synth/hpdcache_sram_wbyteenable_1rw_00000007_00000020_00000080_00000002.sv"
add "$CVA6/common/local/util/tc_sram_fpga_wrapper.sv"
add "$CVA6/common/local/util/sram.sv"
# hpdcache FPGA SRAM adapters (define hpdcache_sram_1rw /
# hpdcache_sram_wbyteenable_1rw on top of fpga-support primitives)
for f in "$CVA6"/common/local/util/hpdcache_sram_*.sv; do add "$f"; done
# fpga-support primitives (SyncSpRam*, AsyncDpRam used by cva6_fifo_v3)
for f in "$CVA6"/vendor/pulp-platform/fpga-support/rtl/{SyncSpRam,SyncSpRamBeNx64,SyncSpRamBeNx32,AsyncDpRam,SyncDpRam,SyncThreePortRam,AsyncThreePortRam}.sv; do add "$f"; done

# ariane wrapper (module; needs core packages compiled first)
add "$CVA6/corev_apu/src/ariane.sv"

# PULP AXI5 AMO adapter used by rtl/pulp_amos_bridge.sv.
AMO="$CVA6/vendor/pulp-platform/axi_riscv_atomics/src"
add "$AMO/axi_riscv_amos_alu.sv"
add "$AMO/axi_riscv_amos.sv"
add "$AMO/axi_res_tbl.sv"
add "$AMO/axi_riscv_lrsc.sv"
add "$AMO/axi_riscv_atomics.sv"
add "$ROOT/rtl/pulp_amos_bridge.sv"
add "$ROOT/rtl/pulp_atomics_bridge.sv"

# ------------------------------------------------ 4. SoC RTL (ours)
# package first, then the rest
add "$ROOT/rtl/generic_soc_pkg.sv"
for f in "$ROOT"/rtl/*.sv; do
    [ "$(basename "$f")" = "generic_soc_pkg.sv" ] && continue
    add "$f"
done
# simulation-only helpers: Xilinx primitive stand-ins (IOBUF) + flash model
add "$ROOT/rtl/sim/sim_prims.sv"
add "$ROOT/rtl/sim/sim_flash.sv"

# ------------------------------------------------ include dirs
INC="$OUT/include_dirs.txt"
{
    echo "$SLB/axi-027f4d374c643ffc/include"
    echo "$SLB/common_cells-9e3acfffbc037bc7/include"
    echo "$SLB/apb-0fe75091e8985ab9/include"
    echo "$SLB/axi_stream-f735fbbf909d68c9/include"
    echo "$SL/src/include"
    echo "$SL/src/regs"
    echo "$CVA6/core/include"
    echo "$CVA6/common/local/util"
    echo "$CVA6/vendor/pulp-platform/obi/include"
    echo "$CVA6/vendor/pulp-platform/common_cells/include"
    echo "$CVA6/vendor/pulp-platform/common_cells/src"
    echo "$CVA6/vendor/pulp-platform/axi/include"
    echo "$CVA6/core/cache_subsystem/hpdcache/rtl/include"
} > "$INC"

# ------------------------------------------------ synth-only list
grep -v "rand_id_queue\|rand_verif\|clk_rst_gen\|sim/sim_prims\|sim/sim_flash" "$ALL" > "$OUT/all_files_synth.txt" || true

echo "wrote $ALL ($(wc -l < "$ALL") files)"
