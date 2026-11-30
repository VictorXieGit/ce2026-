# ML-KEM Project Makefile
PROJECT_C_SOURCES = test.c kem.c indcpa.c poly.c polyvec.c ntt.c reduce.c cbd.c verify.c symmetric-shake.c fips202.c
PROJECT_ASM_SOURCES = keccakf1600.S ntt_asm.S invntt_asm.S poly_asm.S
PROJECT_C_OBJS = $(addprefix obj/,$(PROJECT_C_SOURCES:.c=.c.o))
PROJECT_ASM_OBJS = $(addprefix obj/,$(PROJECT_ASM_SOURCES:.S=.S.o))
PROJECT_OBJS = $(PROJECT_C_OBJS) $(PROJECT_ASM_OBJS)

include ../common/common.mk

# --- ce2026 Part B: separate benchmark firmware (bench.c), test.c untouched ---
# make bench PLATFORM=qemu|stm32      -> bin/bench-<platform>.bin
# make run-bench-qemu PLATFORM=qemu   -> run it in QEMU
# make flash-bench-stm32 PLATFORM=stm32
BENCH_OBJS = obj/bench.c.o obj/bench_ref.c.o $(filter-out obj/test.c.o,$(PROJECT_OBJS))
obj/bench_ref.c.o: CFLAGS += -I.

ifeq ($(PLATFORM),qemu)
BENCH_ELF = elf/bench-qemu.elf
BENCH_PLAT = $(LIBDEPS) $(LDSCRIPT)
BENCH_PLAT_OBJS =
else
BENCH_ELF = elf/bench-stm32.elf
BENCH_PLAT = obj/hal-stm32f4.c.o obj/randombytes.c.o $(LIBDEPS)
BENCH_PLAT_OBJS = obj/hal-stm32f4.c.o obj/randombytes.c.o
endif

bench: $(BENCH_ELF:elf/%.elf=bin/%.bin)

$(BENCH_ELF): $(BENCH_OBJS) $(BENCH_PLAT)
	@echo "  LD      $@"
	$(Q)[ -d $(@D) ] || mkdir -p $(@D)
	$(Q)$(LD) $(LDFLAGS) -o $@ $(BENCH_OBJS) $(BENCH_PLAT_OBJS) -Wl,--start-group $(LDLIBS) -Wl,--end-group

run-bench-qemu: bin/bench-qemu.bin
	$(QEMU) $(QEMUFLAGS) -kernel bin/bench-qemu.bin

flash-bench-stm32: bin/bench-stm32.bin
	st-flash --reset write bin/bench-stm32.bin 0x8000000

.PHONY: bench run-bench-qemu flash-bench-stm32
