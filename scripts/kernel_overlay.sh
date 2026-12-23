#!/usr/bin/env bash
# Apply the tracked kernel-tree overlay (sw/kernel-overlay) on top of the
# extracted kernel source (sw/linux-6.12.47, gitignored -- regenerated from
# the tarball). Copies the custom driver files and inserts the Kconfig /
# Makefile hooks idempotently. Run after extracting the kernel, before the
# first build (the board boots from the built Image, so without this the
# ethernet / SD / GPIO drivers silently disappear on a fresh clone).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K="$ROOT/sw/linux-6.12.47"
OV="$ROOT/sw/kernel-overlay"
[ -d "$K/drivers" ] || { echo "kernel tree not extracted at $K" >&2; exit 1; }

# --- new driver files (copy if missing) ---
mkdir -p "$K"/drivers/net/ethernet/n4ddr
[ -f "$K"/drivers/gpio/gpio-gsoc.c ]               || cp "$OV"/drivers/gpio/gpio-gsoc.c               "$K"/drivers/gpio/
[ -f "$K"/drivers/net/ethernet/n4ddr/n4ddr_eth.c ] || cp "$OV"/drivers/net/ethernet/n4ddr/n4ddr_eth.c "$K"/drivers/net/ethernet/n4ddr/
[ -f "$K"/drivers/net/ethernet/n4ddr/Kconfig ]     || cp "$OV"/drivers/net/ethernet/n4ddr/Kconfig     "$K"/drivers/net/ethernet/n4ddr/
[ -f "$K"/drivers/net/ethernet/n4ddr/Makefile ]    || cp "$OV"/drivers/net/ethernet/n4ddr/Makefile    "$K"/drivers/net/ethernet/n4ddr/

hook() { # hook <file> <grep-anchor> <line-to-append-after-anchor>
    local f=$1 anchor=$2 line=$3
    grep -qF "$line" "$f" || sed -i "/$anchor/a\\$line" "$f"
}

# --- GPIO_GSOC (full Kconfig entry + Makefile hook) ---
if ! grep -q "^config GPIO_GSOC" "$K"/drivers/gpio/Kconfig; then
    cat >> "$K"/drivers/gpio/Kconfig <<'EOF'

config GPIO_GSOC
	tristate "generic-soc AXI-Lite GPIO bank"
	depends on OF
	help
	  GPIO driver for the generic-soc AXI-Lite GPIO banks (Pmod JA bank and
	  the microSD bit-bang bank on the Nexys4 DDR). Registers: OUT 0x00,
	  OE 0x04, IN 0x08.
EOF
    # keep it inside the GPIOLIB if-block: move the trailing endif below it
    python3 - "$K"/drivers/gpio/Kconfig <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
entry = s[s.index("config GPIO_GSOC"):]
head = s[:s.index("config GPIO_GSOC")].rstrip("\n")
if head.endswith("endif"):
    head = head[: -len("endif")].rstrip("\n")
    open(p, "w").write(head + "\n\n" + entry.rstrip("\n") + "\n\nendif\n")
PYEOF
fi
hook "$K"/drivers/gpio/Makefile 'GPIO_ZYNQMP_MODEPIN' 'obj-$(CONFIG_GPIO_GSOC)\t\t\t+= gpio-gsoc.o'

# --- n4ddr ethernet (Kconfig source + Makefile dir hook) ---
hook "$K"/drivers/net/ethernet/Kconfig  '^source "drivers/net/ethernet/8390"' 'source "drivers/net/ethernet/n4ddr/Kconfig"'
hook "$K"/drivers/net/ethernet/Makefile 'obj-$(CONFIG_NET_VENDOR_8390)' 'obj-$(CONFIG_NET_VENDOR_N4DDR) += n4ddr/'

echo "[kernel-overlay] applied"
