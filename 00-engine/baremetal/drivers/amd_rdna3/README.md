# AMD RDNA3 (`gfx1100`) bare-metal driver package

Selected by `-DGPU_TARGET_RDNA3` (`../../gpu_profile.inc`) from
`targets/amd-rdna3.mk`. Included once from `loader.asm`; the base never names
this directory except through that flag. See `../template/README.md` for the
HAL contract and `../../../PORTING_GPU.md` for the porting order.

## What is here

| File | Role |
|---|---|
| `driver.inc` | The package's include order and the `fw_sections` contract stub |
| `pci_ids.inc` | `gpu_pci_id_table` entries for the gfx1100/gfx1101/gfx1102/gfx1103 SKUs |
| `rdna3_regs.inc` | MMIO offsets, GMC/aperture, MQD/HQD dwords, AQL packet offsets |
| `rdna3_strings.inc` | Probe output strings |
| `rdna3_access.inc` | `rd_reg_read`/`rd_reg_write` resolvers, the `RLOAD`/`RSTORE`/`RRMW` macros, VRAM read/write over the BAR0 aperture with the MM-window tail, HDP flush, doorbell write, `rd_ip_base_{set,get}` |
| `rdna3_discovery.inc` | IP discovery table from VRAM: TMR location, per-die IP records, `rd_ip_base[]` |
| `rdna3_gmc.inc` | VMID 0 gfxhub + mmhub system aperture |
| `rdna3_probe.inc` | `gpu_probe`, VRAM sizing, the smoke-test tail |
| `rdna3_queue.inc` | v11 MQD image, HQD load, doorbell aperture, AQL ring |
| `rdna3_smoke.inc` | The compute smoke kernel and `rd_smoke_run()` |
| `rdna3_hal.inc` | The 8 HAL entry points |

## Why the kernel object lives in `kernels/gfx1100/`

`rdna3_smoke.inc` used to carry its own copy of everything needed to build a
dispatchable kernel: a hand-written kernel descriptor plus nine literal
machine-code words. That duplicated `../../../kernels/gfx1100/rdna3.inc`, which
already had both, and the copy was the worse of the two.

**The descriptor was the wrong layout.** The driver wrote the legacy 256-byte
HSAIL `amd_kernel_code_t`. gfx1100 consumes the modern 64-byte descriptor, so
under the layout the CP actually reads those words landed in different fields:

| written | intended | field it actually hit | value the CP saw |
|---|---|---|---|
| `dd 1` | version major | `group_segment_fixed_size` | LDS = 1 |
| `dd 2` | version minor | `private_segment_fixed_size` | private = 2 |
| `dw 1`, `dw 11` | machine kind, version | `kernarg_segment_byte_size` | `0x000b0001` |
| `KCS_RSRC1_WAVE32_8VGPR` | `compute_pgm_rsrc1` | same field | `0x000c0000` |

`rsrc1 = 0x000c0000` is missing `0xE0AC0000`: DX10 clamp, denorms, IEEE, WGP
mode, MEM_ORDERED and FWD_PROGRESS. `llvm-mc -mcpu=gfx1100` emits
`0xE0AC0000` for the same kernel, and `RSRC1_GFX11(8)` computes exactly that.
`rsrc2 = 0x84` and `kernel_code_properties = 0x0408` did agree with the modern
layout, which is what let the mistake survive review — a partial match reads as
a correct one.

`AMD_KD` in `rdna3.inc` emits the layout `llvm-mc` produces and that the
silicon-measured kernels in that pack use. Its trailing `align 256` places the
code at `+0x100`, which is the `entry_byte_offset` this driver already assumed,
so `QUEUE_OFF_PROG` and the AQL `kernel_object` needed no change. What the
merged object now produces:

```
@0x00 group seg 0   @0x04 private 0   @0x08 kernarg 8   @0x10 entry offset 0x100
@0x2c rsrc3 0   @0x30 rsrc1 0xE0AC0000   @0x34 rsrc2 0x84   @0x38 props 0x0408
```

The 41 `KCS_*` / `F_KCS_*` symbols that described the legacy header were
deleted from `rdna3_regs.inc` rather than kept "for reference". A second copy
of a layout that is wrong for this GPU is not reference material; it is the
same bug waiting to be re-copied.

**What the driver kept.** The run loop in `rd_smoke_run()` has no equivalent in
the kernel pack and is the better code: upload through the VMID 0 aperture,
clear `cbuf0[0]` so the wait cannot succeed by luck, `rd_hdp_flush`, fill and
submit the AQL packet, then a *bounded* spin for the magic qword. Bounded and
hand-rolled on purpose — `driver_wait_u64` compares `>= target`, which is
meaningless against a 64-bit pattern rather than a counter.

**What the driver gave back.** The store's GLC+DLC reasoning. `rdna3.inc` only
had a GLC-only variant, and this store is the completion signal the host CPU
polls, so GLC alone is not enough: it bypasses L0 on the write-back path, while
DLC is what invalidates the L0 line. Rather than downgrade the store to match
the macro, `rdna3.inc` gained `G_STOREX_GLC_DLC`. The emitted bytes are
unchanged from the hand-written words, which is the point of the check below.

**NASM include paths.** `%include` resolves relative to the *primary* file
(`baremetal/loader.asm`), not the including file, so the path here is
`../kernels/gfx1100/rdna3.inc` — the same way `../../data.inc` reaches
`../kernels/sm86/dense/sass_sm86.inc`. `rdna3.inc` is self-contained and
defines no name the bare-metal base already used, with one exception:
`runtime.inc` used `V` as the IDT vector-number loop counter, which collides
with `rdna3.inc`'s `%define V(n)`. It is now `VEC`; it is a preprocessor-only
counter and the emitted IDT is byte-identical.

## Checking it

```sh
tests/rdna3_smoke_isa.sh        # from 00-engine/baremetal
```

Checks the merged kernel object the way the kernel pack checks its own kernels:
descriptor fields against what `llvm-mc -mcpu=gfx1100` emits, and the
instruction bytes at `entry_byte_offset` against `tests/rdna3_smoke_kernel.s`.
Against the pre-merge header this fails on four fields, which is the whole
reason it exists. `make -C 00-engine TARGET=amd-rdna3 verify-isa` runs it
together with the pack's 41-kernel check.

## Invariants worth keeping

These are the shapes that were wrong and are now right. Each one is easy to
re-break by reading the helper as if it did something more obvious.

- **`RRMW reg, mask, value` computes `reg = (reg & mask) | value`.** The second
  argument names the bits to *keep*, so clearing a field means passing its
  complement, `~(1 << F_...)`. Passing the field preserves the very bit being
  cleared and drops every unrelated bit in the register. Every selective call
  site had this backwards, which is why `CP_MEC_CNTL` kept ME1/ME2 halted and
  `RLC_CP_SCHEDULERS` never got its scheduler1 tag.
- **`RSTORE`/`RRMW` do not preserve `rax`.** They call `rd_reg_write`, which
  overwrites `rax` with the resolved register address and then with the MMIO read
  value. So a high word has to be re-derived from its source (`>> 44`), never
  produced by shifting `rax` a second time after a `>> 12` - that is how
  `GCVM_CONTEXT0_PAGE_TABLE_{START,END}_ADDR_HI32` got BAR5-derived data.
- **`rd_field_reg` preserves `rax`.** It cannot tail-call `console.inc`'s `hex`,
  which leaves `eax` holding the last digit it printed. `gpu_probe` prints each
  bring-up stage and then tests `eax`, so a tail call turned a failure return of
  `0` into ASCII `'0'` and the stage counted as success - enough to mark a
  bring-up stage complete on a transient failure and skip it forever.
- **A `REP STOS` loop consumes `ecx`, which is an argument register here.**
  `driver_fill_launch` takes `cbuf0_va` in `rcx` and `rd_mqd_build` takes
  `eop_gpu_va` there; both zero their structure with `REP STOS`, so both stored a
  null pointer into the field. Save `rcx` across the loop.
- **`rd_ip_base_set` takes the base in `edx`,** which in the discovery walk is
  also the loop bound holding `num_ips`. Save and restore it around the call.
- **`die_info[]` entries are `{u16 die_id, u16 die_offset}`:** stride 4, offset at
  `+2`. Reading the first u16 hands back the die id, and a first die id of zero -
  the normal case - points the die header at the start of the binary, where
  `BH_BINARY_SIZE` becomes `num_ips` and the binary header gets parsed as IP
  records. The `die_offset` itself is an offset from the start of the *binary*,
  while `die_info[]` is indexed from the `ip_discovery_header`; mixing those two
  walks a table that is not there.
- **`MM_INDEX_HI` is `pos >> 31` of the full 64-bit position,** not of the low
  dword. Deriving it from `ebx` reports every offset below 4 GiB and every one
  between 4 and 8 GiB as `hi = 0`, so a window walk past 4 GiB keeps addressing
  the first 4 GiB.
- **`rd_mm_vram_{read,write}` take `(rdi = vram offset, rsi = CPU pointer,
  edx = length)`.** `rd_vram_{read,write}` hand them the caller's buffer advanced
  by the bytes the aperture already transferred, and keep the remaining length in
  `edx`. Passing the length in `rsi` made the window read write to address
  `<length>` - which for discovery's four-byte signature read, taken before
  `rd_vram_visible` is initialised, was address 4 rather than `rd_sig_tmp`.
  `rd_mm_vram_write` flushes the HDP on the way out and that flush runs through
  `rd_reg_read`, which clobbers `rdx`, so the write helper takes its count back
  in `eax`.
- **A hub that never acknowledges its invalidate has not flushed its TLB.**
  `rd_gfxhub_identity` and `rd_mmhub_identity` return the ACK status and
  `rd_gpuvm_init` fails and clears `rd_gpuvm_ready` if either timed out, rather
  than publishing a working identity mapping over stale translations.
- **Every table cursor is bounded against `r10`,** one past the bytes actually
  read into `rd_disc_buf`. amdgpu gets this protection for free by parsing
  through a mapped pointer into VRAM it owns; here the table is a copy in a fixed
  buffer, so the check has to be explicit.
- **Bring-up is staged, not all-or-nothing.** `rd_bringup_stage` holds the
  highest stage that completed - 1 `driver_init_hw`, 2 `rd_gpuvm_init`,
  3 `rd_queue_init`, 4 `rd_smoke_run` - and each stage is skipped only if it
  already ran. A single done-flag cannot express both requirements at once: set
  it before the first register write and a stage-2 failure can never be retried
  through the `gpu` verb, set it only at the end and a successful run re-enters
  the sequence and rewrites the HQD block while `CP_HQD_ACTIVE` is set, which is
  the one thing that wedges a live queue. Stage numbers start at 1 so that 0
  means "nothing has run", and the bump-pointer rewind happens only at stage 0.
  Retrying a failed stage leaks that stage's previous VRAM block; rewinding
  instead would orphan a block the page table walker or the queue may still use.
- **The automatic boot pass writes no control register.** `loader.asm` calls
  `gpu_probe` during boot, and on a real card that card may be the one UEFI GOP
  is driving for the console. Bring-up unhalt's MEC ME1, programs an HQD over
  whatever the firmware left there and dispatches into it with no PSP/SMU
  handshake and no GC microcode loaded — a sequence amdgpu only ever performs
  after `gfx_v11_0_early_init`, `mcUcodeLoadStart` and a mode-2 reset. Running
  that unattended, on the console device, on a machine whose only output is that
  same console, is how a bring-up attempt loses the log it was meant to produce.
  `rd_probe_pass` counts the passes; the first one reports what the card said and
  stops, and bring-up runs when `gpu` is typed at `m0>`, where a human is
  watching and a failed stage can be retried. The first pass still writes the PCI
  command bits and the NBIO `MM_INDEX`/`MM_INDEX_HI` read-window address
  registers — address selection for a read, not device state.
- **No register is written before IP discovery is validated.** Stage 2 is the
  first writer, so `gpu_probe` stops there when `rd_disc_ok` is 0 and prints
  `IP discovery table not validated`. Otherwise every `RSTORE` resolves against
  the navi10 fallbacks `rd_ip_base_seed` left in `rd_ip_base[]` - a table this
  card never confirmed, so a write could land on an offset belonging to some
  other IP block. Reads are harmless, so sizing and the status reads still run
  either way and a failed discovery still reports what the card said.

## Status

Linux-static is verified on an RX 7900 XTX (see `../../../kernels/gfx1100/README.md`
for measured tok/s and greedy-token parity). **This bare-metal path has never
run on silicon.** The negative path is confirmed under QEMU/OVMF with no AMD
card: the image boots and reports no RDNA3 device. Note that mainline routes
gfx11 user queues through MES (`mes_v11_0` `add_hw_queue`); this driver programs
the HQD directly, which is the open question for a first real run.

What a first boot should do, and what it is not expected to do: boot to `m0>`
with the read-only pass printed, having reported the BAR map, the discovery
table, VRAM sizing and the status registers. **It is not expected to reach a
running queue.** PSP and SMU firmware are never loaded and the GC PFP/ME/MEC/RLC
microcode is never uploaded — the 9 blobs are embedded and pinned but nothing
consumes them — so stages 3 and 4 are expected to fail on real hardware, and
amdgpu would not attempt them at all before `mcUcodeLoadStart`. A first run that
prints the read-only report and then fails cleanly at stage 3, with the console
still alive, is the expected good outcome.

**Media: `make -C 00-engine/baremetal TARGET=amd-rdna3 usb-esp`.** That writes a
whole-disk GPT image (`build/llm-asm-amd-rdna3-usb.img`) with one FAT32 ESP at
the 1 MiB alignment and `/EFI/BOOT/BOOTX64.EFI` on it, which is what a real
machine's firmware boots unprompted. `usb-img` is the other packer and is the
wrong one here: it builds the Qwen3.5 image and writes an `ASMLGGUF` superblock
past the ESP that only `drivers/nvidia_ga10x/ga10x_qwen35.inc` reads, and this
target streams no payload - the 9 gfx1100 blobs are linked into the image and
`loader.asm` embeds a FAT manifest only under `GPU_HAS_NVIDIA_DRIVER`, so there
is no `MODEL.DAT` to find. Pass `ESP_MIB=` to size the partition; 64 MiB is
roomy for a 2.2 MiB loader and leaves the stick usable for other files.

**Capture the log over COM1, not over the network.** The image has a working
network stack and an HTTP server even on this target, and `GET /screenshot`
returns the whole GOP framebuffer as a 32-bit BMP - but that framebuffer is
`[fb]`, and on a machine whose only GPU is the card being brought up, GOP is
running *on that card*. A bring-up failure that wedges the GPU takes the
framebuffer with it, so the screenshot channel dies exactly when it is needed.
COM1 does not: `serial_init` probes a 16550 at 0x3F8 and every console write
goes out both GOP and COM1, so a motherboard header plus a USB-serial adapter
gives a log that survives a GPU wedge, a hang and a power cycle. There is no FAT
write path in the bare-metal image, so COM1 and GOP are the only two exits.
`net_poll` runs only in the idle and console loops, never during bring-up, so
the network is a snapshot of a healthy screen, not a live stream.

Things a first silicon run should then check, in order, with the `gpu` verb
re-run between stages so a failure can be retried without re-flashing:

- **The HDP flush offset.** `rd_hdp_flush` writes a dword at
  `rd_mmio + HDP_MEM_FLUSH_BYTE`, where the offset is
  `MMIO_REG_HOLE_OFFSET(0x80000 - 4096) + 0`. amdgpu instead uses
  `adev->rmmio_remap.reg_offset`, which it derives from the BAR length, and the
  alternative reading is
  `SOC15_REG_OFFSET(NBIO, 0, mmBIF_BX_PF0_HDP_MEM_COHERENCY_FLUSH_CNTL) << 2` -
  a completely different address, in a block whose register *is* defined here
  (`R_BIF_BX_PF0_HDP_MEM_COHERENCY_FLUSH_CNTL`, index `0x000f7`, BASE_IDX 2,
  IP_NBIO). Neither reading has been checked against hardware, so the first run
  should read both and confirm which one the card actually honours before
  trusting any CPU-side VRAM write.
- **`rd_ip_base[]` against the discovery table,** now that stage 2 refuses to run
  on fallbacks: if discovery fails on a real card, the report still shows the TMR
  offset and `num_ips`, which is what is needed to fix the parser.
- **BAR sizes** - MMIO length against the 2 MiB hole assumption above, and the
  doorbell aperture against `CP_HQD_VMID`/`CP_MEC_DOORBELL_RANGE`.
- **Whether a directly programmed HQD is accepted at all** on gfx11, which is the
  MES question above.
