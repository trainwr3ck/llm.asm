; ============================================================================
; gpu_profile.inc - which GPU driver this image was built for
;
; The base reaches its GPU through build flags, exactly like gpu_strings.inc
; does for the per-target names. A target file passes one -DGPU_TARGET_* (see
; targets/*.mk -> BAREMETAL_DEFINES):
;
;   -DGPU_TARGET_GA10X / _AD10X / _GB20X   NVIDIA driver in the image
;   -DGPU_TARGET_RDNA3                     AMD RDNA3 driver in the image
;
; This file turns those flags into GPU_HAS_NVIDIA_DRIVER, the single macro the
; base guards its NVIDIA regions on, and defaults it on when a build names no
; driver. That default is deliberate: it is what loader.asm, data.inc and
; console.inc did before any driver flag existed, so every target that built an
; image beforehand still builds the same image.
;
; A new GPU opts out by naming itself with -DGPU_TARGET_*, and supplies its
; driver under drivers/<name>/ - no base file is edited, and no other vendor's
; code or data lands in the image.
;
; Include this before anything that guards on it.
; ============================================================================
%ifndef GPU_PROFILE_INC
%define GPU_PROFILE_INC

; Every NVIDIA SKU family in this image uses the GA10x driver sources: Ada and
; Blackwell reuse them (see targets/nvidia-ad10x.mk and targets/nvidia-gb20x.mk).
%ifdef GPU_TARGET_GA10X
    %define GPU_HAS_NVIDIA_DRIVER
%endif
%ifdef GPU_TARGET_AD10X
    %define GPU_HAS_NVIDIA_DRIVER
%endif
%ifdef GPU_TARGET_GB20X
    %define GPU_HAS_NVIDIA_DRIVER
%endif

; A build that names no GPU driver gets the NVIDIA one, matching the pre-flag
; behaviour of the base. A target that names a different driver must not get it.
%ifndef GPU_TARGET_RDNA3
    %ifndef GPU_HAS_NVIDIA_DRIVER
        %define GPU_HAS_NVIDIA_DRIVER
    %endif
%endif

%endif
