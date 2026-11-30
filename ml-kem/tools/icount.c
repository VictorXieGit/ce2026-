/*
 * icount.c - host tool (not part of the firmware).
 *
 * Reads a QEMU execution trace produced with
 *     qemu-system-arm ... -accel tcg,one-insn-per-tb=on -d exec,nochain -D <fifo>
 * In that mode QEMU emits one "Trace" line per executed instruction, e.g.
 *     Trace 0: 0x7f.. [00800408/0000000000003c2c/00000110/ff020201]
 * where the second field is the guest PC.
 *
 * Every time the PC equals MARKER (the address of hal_get_time) we close the
 * current interval and print how many instructions were executed since the
 * previous marker hit. test.c and bench.c both call hal_get_time() right
 * before and right after each benchmarked function, so every second interval
 * is the instruction count of one benchmark.
 *
 * Usage: icount <marker-address-hex> < trace
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv)
{
    char line[512];
    unsigned long long count = 0;
    unsigned long marker;
    int started = 0;

    if (argc != 2) {
        fprintf(stderr, "usage: %s <marker-hex>\n", argv[0]);
        return 1;
    }
    marker = strtoul(argv[1], NULL, 16) & ~1UL; /* clear Thumb bit */

    while (fgets(line, sizeof line, stdin)) {
        char *p = strchr(line, '[');
        unsigned long pc;
        if (!p || strncmp(line, "Trace", 5) != 0)
            continue;
        p = strchr(p, '/');
        if (!p)
            continue;
        pc = strtoul(p + 1, NULL, 16);
        if (pc == marker) {
            if (started)
                printf("%llu\n", count);
            started = 1;
            count = 0;
        }
        count++;
    }
    return 0;
}
