# ChanceScale for non-exact ratios (`chancescale_ratio.hlsl`)

Same three passes as `chancescale.hlsl` (CSBase, CSGrad, CSApply, same bindings and constant-buffer prefix), with four
new constants at the end of `Params`: `RatioX`, `RatioY` (output / input per axis, i.e. `OutW/InW`, `OutH/InH`),
`InMode`, one pad word. The constant buffer is now 96 bytes (was 80).

## Mapping (what changed against the x2 shader)

- Source position `s = (O + 0.5) / Ratio - 0.5` per axis (was `(O + 0.5) * 0.5 - 0.5`). The cubic base uses it as before.
- Nearest input pixel `n = floor(s + 0.5)` (clamped), offset `d = s - n`, in [-0.5, 0.5).
- Phase bit per axis = `d >= 0` (0: the input pixel centre lies to the right of the output pixel, 1: to the left). The
  four filter phases are `2 * bitY + bitX`: the 2x2 classes of the output pixel relative to its nearest input pixel.
  At Ratio 2, `d = -0.25` for even O and `+0.25` for odd O, so the bit is `O % 2`, and `n = O / 2`: exactly the old
  `(y % 2) * 2 + (x % 2)` and `ly = y / 2`. Pattern-table key: the 3x3 neighbourhood of `n`.
- Exact x2 is bit-for-bit the old output (checked on the GPU with Direct3D 11 on two frames, `array_equal` True).
- Ties (`d` exactly 0 or -0.5) can occur at some ratios (1.957 in y: every 45th row). Either class is valid there; GPU
  (float32) and numpy (float64) may pick different ones; that is the only difference seen (see NOTES).
- `InMode = 1`: the input is linear 0..1 (`InScale` 255, `OutScale` 1/255): sRGB-encoded on every load, decoded on store.

## IMPORTANT: use a model trained for ratios

The shipped x2 model (`chancescale_game.npz`) with this shader at an inexact ratio is far WORSE than plain Lanczos
(-8 to -17 dB at 1.96 to 1.5). The filters exploit the exact 2x2 box structure; a drifting phase breaks them. A model
trained on mixed ratios (`tools/chancescale/ratio/train_ratio.py`, same file format, same tables sizes) fixes this
and beats Lanczos at every ratio. Details, numbers and the engine recommendation: `tools/chancescale/ratio/NOTES.md`.

Engine compile: `fxc -T cs_5_1` OK for all three entries (warnings only: X4000 on `Kc`, X3556 integer modulus; the first
exists in the x2 shader too). `dxc -spirv` OK.
