# Launcher optimizers: what exists and what was not done

## Already tuned by AURA itself (launch-aura.ps1 and the launcher plan)
- Game process priority: AboveNormal, set after the game starts.
- Spin-wait: LARP_WAIT_SPIN_US=50; frame thread priority; audio decode thread.
- Shader compile wait cap: LARP_PIPELINE_WAIT_MS=12; shader cache in the package `cache` folder.
- Dynamic LOD: LARP_DYN_LOD=15,19,0.5,0.75.
- Upscaler / render scale / frame generation: chosen in the launcher (LARP_UPSCALER, LARP_UPSCALER_SCALE, LARP_FRAME_GENERATION).
- CPU patches for the console's AMD instructions (SSE4A, CLZERO, MWAITX).
- NVIDIA shader heap check (512 MiB -> 1024 MiB, needs one admin click) and a page-file size warning.

## Added in the "Оптимизации" group (branch opt2/launcher)
All items are off or read-only by default and are not saved between launcher runs.
- Process priority choice (default keeps AboveNormal; Normal and High are opt-in; applied after start).
- "Physical cores only (no SMT)": affinity mask 0x555 on a 6-core/12-thread Ryzen 5 3600. Off by default.
- Power plan: read-only status and a hint; the button asks for confirmation (default answer No) before `powercfg /setactive`.
- Sizes of old logs, the package cache and the driver shader cache (read-only, button to refresh).
- Clear old logs (keeps the 3 newest) and clear the NVIDIA/AMD driver shader cache, each with a confirmation. Disabled while the game runs.
- Optional "frame hints" from play.log written into logs\launcher.log after the game exits.

## Candidates NOT implemented, and why
- Clearing the package `cache` folder (the game's own compiled pipelines): rebuilding takes a long time, the risk to the user is higher than the gain. Size is shown only.
- Real-time priority: can freeze the whole PC; not offered.
- Core parking / processor-state registry tweaks, disabling Game Bar or Defender, MMCSS or timer-resolution changes: system-wide, need admin rights and are hard to undo from a launcher; they break the "nothing system-wide without a click" rule.
- Pinning to a single CCX of the Ryzen 5 3600 (cores 0-2 + SMT): not measured, can reduce performance; only the physical-core hint was added.
- Automatic power plan switching around the game run: would change a system setting without a user click.
- Per-launch persistence of the new options (options.ini): the package ini format is parsed by launch-aura.ps1 and rejects unknown keys with a warning, so a separate settings file would be needed first.
- GPU clock/power limits or driver profile edits beyond the existing shader-heap fix: vendor tools needed, admin rights.
- Frame-time statistics with a known format: the play.log line format is not documented here; the parser looks for "frame time ... ms" and "N fps" and reports "not recognised" otherwise. Not validated against a real play.log.
- Free-RAM/standby-list cleaning: no measured benefit, needs admin rights.
