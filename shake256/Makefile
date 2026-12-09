# SHAKE256 Project Makefile
# Modify the source lists below to add your own C and assembly files

# Which Keccak-f[1600] assembly to link:
#   KECCAK=lazyrot (default) : v3, lazy rotation + early theta parity
#                              (KeccakF1600_StatePermute_LazyRot.S)
#   KECCAK=v2                : v2, bit-interleaving (KeccakF1600_StatePermute.S)
# Run "make clean" when switching between the two.
KECCAK ?= lazyrot

# Add your C source files here:
PROJECT_C_SOURCES = test.c shake256.c
# Add your assembly source files here:
ifeq ($(KECCAK),v2)
PROJECT_ASM_SOURCES = KeccakF1600_StatePermute.S
else
PROJECT_ASM_SOURCES = KeccakF1600_StatePermute_LazyRot.S
endif

# Convert sources to object file paths
PROJECT_C_OBJS = $(addprefix obj/,$(PROJECT_C_SOURCES:.c=.c.o))
PROJECT_ASM_OBJS = $(addprefix obj/,$(PROJECT_ASM_SOURCES:.S=.S.o))
PROJECT_OBJS = $(PROJECT_C_OBJS) $(PROJECT_ASM_OBJS)

# Include the common build infrastructure
include ../common/common.mk

ifneq ($(KECCAK),v2)
CFLAGS += -DKECCAK_LAZYROT
endif
