#!/bin/bash
# Count executed instructions per benchmark in QEMU (QEMU has no cycle counter).
# Usage (from ml-kem/):  tools/icount.sh bin/qemu.bin elf/qemu.elf
#                        tools/icount.sh bin/bench-qemu.bin elf/bench-qemu.elf
# Prints one count per hal_get_time() interval; odd lines (1st, 3rd, ...) are the
# benchmarked calls, even lines are the code between two benchmarks (printing).
set -e
BIN=$1; ELF=$2
DIR=$(cd "$(dirname "$0")" && pwd)
[ -x "$DIR/icount" ] || cc -O2 -o "$DIR/icount" "$DIR/icount.c"
MARK=$(arm-none-eabi-nm "$ELF" | awk '$3=="hal_get_time"{print $1}')
FIFO=$(mktemp -u); mkfifo "$FIFO"
"$DIR/icount" "$MARK" < "$FIFO" > "$FIFO.counts" &
qemu-system-arm -M mps2-an386 -nographic -semihosting -kernel "$BIN" \
    -accel tcg,one-insn-per-tb=on -d exec,nochain -D "$FIFO" > "$FIFO.out"
wait
cat "$FIFO.out" >&2
awk 'NR%2==1' "$FIFO.counts"
rm -f "$FIFO" "$FIFO.counts" "$FIFO.out"
