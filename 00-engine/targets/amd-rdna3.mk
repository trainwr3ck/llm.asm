# Target profile: AMD RDNA 3 (gfx1100)
# Target SKUs: RX 7900 XTX (gfx1100), RX 7900 XT/X (gfx1101), RX 7800 XT/7700 XT (gfx1103),
#              RX 7600 (gfx1102), RX 7400 (gfx1106), Steam Deck OLED (gfx1102)
# Status: HOST TOOLCHAIN ONLY. The gfx1100 ISA encode/decode toolchain
#         (00-engine/tools/rdna-toolchain) is complete and CI-tested; no GPU kernel pack,
#         bare-metal driver, or runtime port exists yet. HELP WANTED.
# Notes:
#   - kernels/ currently ships only the NVIDIA sm86 pack; there is no gfx1100 kernel
#     directory, so `make TARGET=amd-rdna3` cannot build GPU binaries yet.
#     UNPORTED_BINS below keeps `make linux` from claiming unported artifacts.
#   - The RDNA3 ISA codec (pure Python, 192/192 golden round-trip vs llvm-mc) lives in
#     00-engine/tools/rdna-toolchain and is exercised by CI independently of TARGET.
#   - Boot/dispatch plan (PSP/MEC/SDMA firmware load, AQL packets, GART/GPUVM):
#     see 00-engine/PORTING_GPU.md, section "AMD RDNA 3 / CDNA".

TARGET_NAME       := amd-rdna3
GPU_VENDOR        := amd
GPU_ISA           := gfx1100
GPU_DRIVER        := amd_rdna3
GSP_FIRMWARE      ?=
BAREMETAL_DEFINES := -DQWEN35_ENGINE -DGPU_TARGET_RDNA3

# No gfx1100 kernel pack or driver exists yet; refuse to build unported binaries.
UNPORTED_BINS     := asm-llm-gpu qwen35 multi-arch asm-llm-server llm-asm asm-llm-gpu-os