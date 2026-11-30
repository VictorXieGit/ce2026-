#!/bin/bash
# Run the bench firmware in QEMU and print, for every benchmark, the number
# of executed instructions (minus the measured hal_get_time overhead).
# Usage (from ml-kem/):  make bench PLATFORM=qemu && tools/bench-qemu.sh
set -e
cd "$(dirname "$0")/.."
OUT=$(mktemp)
tools/icount.sh bin/bench-qemu.bin elf/bench-qemu.elf 2>"$OUT" > "$OUT.cnt"
grep -E '^\[(OK|FAIL)' "$OUT" || true
grep '^BENCH ' "$OUT" | sed 's/^BENCH //' > "$OUT.names"
paste -d'|' "$OUT.names" "$OUT.cnt" | awk -F'|' '
  NR==1 { ov=$2; printf "%-24s %10s\n", "function", "instructions"; next }
  { printf "%-24s %10d\n", $1, $2-ov }'
grep -E 'ALL GOOD|FAILED' "$OUT"
rm -f "$OUT" "$OUT.cnt" "$OUT.names"
