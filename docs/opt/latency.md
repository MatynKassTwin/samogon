# Latency map (input to present)

Status: read from the source on branch `opt2/latency`. Nothing here was measured on a GPU; every "ms" idea is untested.

## Where lag is added, in order

1. Title update thread: reads pads at the start of an in-game tick. With NVIDIA Reflex (`reflex.rs`, `LARP_REFLEX`, default on) the driver sleeps this thread so input is read late (`LARP_REFLEX_SLEEP=0` turns the sleep off and allows one queued frame).
2. Render thread -> submit thread: the title keeps its own frame pipeline (tick N+1 simulates while frame N is submitted). The layer cannot shorten it except through Reflex pacing.
3. Submissions are sent ahead (`host.rs`, `late()`): the CPU does not wait for the card, so presents sit "in the air" (`PresentsAhead` stats in the debug frame line show how many). Depth is bounded by the title's own fences, not by a layer setting.
4. Frame pacing (`pace.rs`, `LARP_PACE_FPS`, off): holds the present to a fixed grid; adds up to one interval of delay by design (for even frame generation), sleep to 2 ms before the slot then spin.
5. Present: `swap_chain.Present(0, ALLOW_TEARING if supported)`, flip-discard, `BUFFERS = 2` (`host.rs`). Interval 0 plus tearing means no vsync wait. The swap chain had no waitable object, so DXGI queued up to 3 frames: this was the one unbounded queue the layer owned.
6. Frame generation: Streamline DLSS-G (`slfg.rs`, proxy swap chain, more buffers via `LARP_SL_BUFFERS`) and XeSS FG (`xefg.rs`) hold one real frame back to interpolate between two (inherent latency of about one frame interval). `mvfg.rs`/`mfg.rs`/`fsrfg.rs` likewise interpolate between a held frame and the newest.
7. Display: variable refresh when tearing is available; otherwise the fixed refresh.

## Ranked ideas

1. Cap DXGI's queued frames (done, opt-in: `LARP_MAX_FRAME_LATENCY`). Expected saving up to two frame times when the title is CPU-ahead of the screen; no effect when the card is the bottleneck. Not measured.
2. Wait on the waitable object at the start of the title's tick rather than just before Present, so input is sampled after the wait. Needs a hook on the update thread (`Hooks::ingame_tick`); riskier, not done.
3. `LARP_PACE_FPS` sleep granularity: spin is up to 2 ms of busy CPU; a waitable timer (high resolution) would cut CPU use without changing the slot. Low value, not done.
4. Past-only frame generation (extrapolate instead of holding a frame back): removes about one frame interval but is a new algorithm with image-quality risk; needs GPU-vs-reference measurement. Not done.
5. `BUFFERS` 3 -> 2 is already 2; nothing to gain.
6. Default `LARP_MAX_FRAME_LATENCY=2`: only after a before/after run on hardware; kept off now.

## Safety of the change

- Default behaviour is unchanged: the flag, the object and the wait exist only when the variable is 1 to 3.
- The wait has a 100 ms timeout, so a stuck object costs one frame, not a hang.
- Not applied when Streamline or XeSS own the swap chain.
- The flag is carried through `ResizeBuffers` (swap_chain_flags), as DXGI requires.
- Verified: `cargo check` and unit tests (parse, flag value). NOT verified: actual swap chain creation, the wait, resize with the flag, tearing combined with the flag, because the game was not run.
