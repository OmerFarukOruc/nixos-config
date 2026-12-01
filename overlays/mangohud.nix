# Upstream src/gpu.cpp (v0.8.4 and master 14e38c67) starts NVML for every
# NVIDIA GPU, whatever pci_dev selects. Drop the patch when that changes.
# docs/nixos-rog.md (RTX 4070 sleep) has the measurements.
_final: prev: {
  mangohud = prev.mangohud.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./mangohud-selected-gpu.patch ];
  });
}
