# ChanceScale on real captured frames / ChanceScale на реальных кадрах

Tools / Инструменты (`tools/chancescale/frames/`, Python 3, numpy; Pillow and scipy are NOT required):

| file | what |
|---|---|
| `eval_frames.py` | compare bicubic / Lanczos-3 / ChanceScale on PNG frames: PSNR, SSIM (luma, window 7), CSV, summary.md, zoom crops |
| `train_on_frames.py` | train an x2 model from PNG frames (numpy, no GPU), held-out PSNR versus Lanczos |
| `make_synth_frames.py` | synthetic PNGs from the ChanceLM scene (to try the tools; needs the private ChanceLM checkout) |
| `gpu_cs.py` | runs the HLSL passes through dxc -spirv + wgpu for one picture (needs `wgpu`) |
| `chancelm_upscale.py` | copy of ChanceLM `upscale.py` (calibrate() got an `lr_ys` argument; the original is untouched) |
| `pngio.py`, `common.py` | PNG read/write (Pillow if present, else numpy+zlib), resamplers, metrics |

---
## English

### How to record frames
1. Run the game at the **output** resolution you play at (for example 1920x1080 or 1280x720), upscaler **off**, anti-aliasing as you would
   normally play (TAA on is fine: the model learns to match whatever the truth looks like). HUD on or off, as you like; keep it the same.
2. Take screenshots as **PNG, lossless** (not JPEG, not video: compression noise would be learned). Windows Game Bar / the game's photo mode /
   OBS "screenshot" all work if they save at full resolution without scaling. Check that the file size in pixels equals the game resolution.
3. Take **100 or more** frames, at least 1 s apart, from different places, lighting, camera angles, including empty sky, thin lines
   (wires, fences), text, foliage, faces/characters. Avoid motion blur and fade-in/out frames. 20 frames are enough for a first try.
4. Put them in one folder: `frame_0000.png, frame_0001.png, ...` (names sorted = time order; every 5th frame is held out for testing).
5. What to send: the folder (zip; 100 frames of 1080p are about 150-300 MB) or, to save space, only the PNGs. Do not send anything but
   game screenshots. Optional but valuable: **the same 10-20 views rendered at half resolution** (e.g. 960x540) in a second folder for
   the "aliased" model (see limits).

### Steps and time (measured on 12 CPU threads, numpy using one core; synthetic 1280x720 frames; the GPU step was NOT run, see status)
| step | command | time |
|---|---|---|
| evaluate | `python eval_frames.py frames --model m.npz --dxc <dxc.exe> --out out` | numpy: about 3 s per 1280x720 frame (0.6 s of it metrics); GPU: not measured |
| train | `python train_on_frames.py frames --out m.npz --crops 6` | 24 frames of 1280x720, 4 crops each: 38 s total (count 0.12 s/crop, pattern table 0.37 s/crop) |
| 100 frames 1080p | `--crops 12 --lut-crops 300` | estimate: read PNGs 1-3 min (Pillow) or 5-10 min (fallback), count about 2.5 min, table 2 min: **under 10 minutes**, peak memory about 0.3 GB (a whole 1080p frame in float64 needs about 0.8 GB per copy: that is why training uses 256x256 crops) |

Pattern: count (`add`) accumulates A^T A per bucket, so more crops only cost time linearly. The memory limit is the crop size.

Model for the engine: the `.npz` is the same format as the shipped models (angles 16, 5 strength buckets, 3 coherence, 7x7, pattern table).
Convert with `tools/chancescale/export_model.py` as before.

### Results on synthetic frames (ChanceLM scene, 24 frames of 1280x720, 4 held out; numpy ChanceScale, not the GPU)
Mean over the 4 held-out frames, PSNR dB / SSIM:

| run | bicubic | Lanczos | ChanceScale | gain over Lanczos |
|---|---|---|---|---|
| box input x2, model trained on box | 34.15 / 0.9251 | 34.30 / 0.9281 | 35.09 / 0.9422 | +0.79 dB |
| aliased input x2 (every 2nd pixel), model trained aliased | 31.22 / 0.8848 | 30.98 / 0.8809 | 32.84 / 0.9231 | +1.86 dB |
| box input factor 1.5, the box-trained x2 model, result resized back | 36.02 / 0.9517 | 36.29 / 0.9551 | 37.37 / 0.9663 | +1.07 dB |
| box input x2, the shipped game model (trained on other scene frames) | 34.15 / 0.9251 | 34.30 / 0.9281 | 35.01 / 0.9391 | +0.71 dB |

train_on_frames.py own held-out check (32 crops of 384x384): box 36.06 vs Lanczos 34.93 (+1.13 dB), aliased 33.42 vs 31.48 (+1.94 dB).
Caveats: one synthetic scene, so the numbers say the tools work, not how it will do on the game. The shipped game model already
gets +0.71 dB here (the scene is its training domain). Real captures may differ much.

### Limits
- `--input-mode aliased` is a nearest-neighbour subsample of the full-res capture. A real low-res render has its own jitter, texture filtering and
  shader aliasing; a subsample does not. Treat the aliased model as a rough approximation; paired captures (same camera at both resolutions)
  would be right but are not implemented. In aliased mode the pattern table is trained without mirrored copies (a mirrored subsample has a different phase).
- Factor 1.5: ChanceScale is x2, so the 2x result is larger than the frame and is resized back (Lanczos). The box-trained x2 model is used as is.
  The low-res input for 1.5 is an exact area average (`pngio.resize_area`), which is not exactly what a game's render does.
- If the truth is a TAA/DLSS capture, the "box low-res" is sharper and cleaner than what the game really renders at low resolution;
  the gain on real low-res renders will be lower than on box input.
- FSR1 comparison is not included (optional; it needs the opt/fsr1 shader and its constants). Not done.
- Training uses luma only (as ChanceLM); chroma goes through the cubic filter.

### Status (honest)
- Run and measured: `train_on_frames.py`, `eval_frames.py --no-gpu`, PNG IO, resamplers, metrics (compared with scipy: the box filter matches to 1e-13).
- NOT run: the GPU path (`gpu_cs.py`, `eval_frames.py` without `--no-gpu`): `wgpu` was missing from this machine's Python during
  the work (site-packages of Python 3.14 were emptied by something outside this task; no installs were allowed), so it was not executed
  after being condensed from `test_gpu.py`; it uses the same bindings and buffers as that file, only for one picture. Run `eval_frames.py` once
  without `--no-gpu` and compare with `--no-gpu` on one frame (should agree to about 0.001 dB) before trusting it. fxc: no shader was changed.
- Used interpreter: `C:/Users/matve/AppData/Local/Pantograph/audio-venv/Scripts/python.exe` (numpy 2.5.4, Pillow, scipy; no wgpu).

---
## Русский

### Как записать кадры
1. Запустите игру в **выходном** разрешении, в котором играете (например 1920x1080 или 1280x720), апскейлер **выключен**, сглаживание как обычно
   (TAA можно: модель учится приближать то, что видно в эталоне). HUD включён или нет, как удобно, но одинаково везде.
2. Скриншоты в **PNG без потерь** (не JPEG и не видео: шум сжатия модель выучит). Подходят Game Bar, фоторежим игры, скриншот в OBS, если они
   сохраняют полный размер без масштабирования. Проверьте, что размер файла в пикселях равен разрешению игры.
3. **100 и более** кадров, интервал не меньше секунды, разные места, свет, углы камеры; пустое небо, тонкие линии (провода, заборы), текст,
   листва, персонажи. Без размытия движения и без кадров затемнения. Для первой пробы хватит 20 кадров.
4. Одна папка: `frame_0000.png, frame_0001.png, ...` (порядок имён = порядок по времени; каждый 5-й кадр уходит в проверку).
5. Что прислать: папку (zip, 100 кадров 1080p примерно 150-300 МБ). Только скриншоты игры, ничего больше. Желательно: **те же 10-20 видов в половинном
   разрешении** (960x540) во второй папке, для «aliased»-модели (см. ограничения).

### Шаги и время (12 потоков, numpy на одном ядре; синтетика 1280x720; шаг на GPU НЕ запускался, см. статус)
| шаг | команда | время |
|---|---|---|
| оценка | `python eval_frames.py frames --model m.npz --dxc <dxc.exe> --out out` | numpy: около 3 с на кадр 1280x720; GPU: не измерено |
| обучение | `python train_on_frames.py frames --out m.npz --crops 6` | 24 кадра 1280x720, по 4 фрагмента: 38 с всего |
| 100 кадров 1080p | `--crops 12 --lut-crops 300` | оценка: чтение PNG 1-3 мин (с Pillow) или 5-10 мин (без), подсчёт около 2,5 мин, таблица 2 мин: **до 10 минут**, память около 0,3 ГБ (целый кадр 1080p в float64 это около 0,8 ГБ на копию, поэтому обучение идёт по фрагментам 256x256) |

Модель получается в том же формате `.npz` (16 углов, 5 корзин силы, 3 когерентности, 7x7, таблица шаблонов); в движок её переводит
`tools/chancescale/export_model.py`.

### Результаты на синтетике (сцена ChanceLM, 24 кадра 1280x720, 4 в проверке; ChanceScale на numpy, не на GPU)
Таблица выше (English, "Results"): на входе «box» ChanceScale лучше Lanczos на +0,79 дБ, на «aliased» на +1,86 дБ, при факторе 1,5 на +1,07 дБ,
готовая игровая модель на +0,71 дБ. Это одна синтетическая сцена: цифры показывают, что инструменты работают, а не то, как будет в игре.

### Ограничения
- `aliased` это выборка каждого второго пикселя полного кадра; у настоящего рендера в низком разрешении свои дрожание, фильтрация текстур и
  алиасинг шейдеров. Нужны парные снимки (одна камера в двух разрешениях): не реализовано. В режиме aliased таблица шаблонов учится без отражений.
- Фактор 1,5: ChanceScale удваивает, результат больше кадра, его уменьшают обратно Lanczos. Вход 1,5 это точное усреднение по площади.
- Если эталон снят с TAA/DLSS, «box»-вход чище и резче настоящего рендера, выигрыш на реальном рендере будет меньше.
- Сравнения с FSR1 нет (не сделано). Обучение только по яркости, цвет идёт через кубический фильтр.

### Статус
- Запущено и измерено: обучение, оценка `--no-gpu`, чтение/запись PNG, метрики.
- НЕ запускалось: путь на GPU (`gpu_cs.py`, `eval_frames.py` без `--no-gpu`): на машине пропал пакет `wgpu` из Python 3.14 (папку site-packages
  кто-то очистил посреди работы, установка запрещена). Перед использованием прогнать один кадр с `--no-gpu` и без него: разница должна быть порядка 0,001 дБ.
