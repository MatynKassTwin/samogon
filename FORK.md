# Происхождение и авторство / Origin and credits

Этот репозиторий — неофициальный форк AURA. Он не связан с авторами ни одного из проектов ниже и не является их официальным репозиторием.
This repository is an unofficial fork of AURA. It is not affiliated with, or an official repository of, any of the projects below.

## Цепочка / Chain

1. **larp** — [larpcity/larp](https://github.com/larpcity/larp). Авторы larp. Слой совместимости Xbox Series → Windows Direct3D 12. GPL-3.0-or-later.
2. **AURA** — [nogueiraaaabb/aura](https://github.com/nogueiraaaabb/aura). Форк larp с правками под NVIDIA GTX 16 и RTX. Авторы AURA (GitHub `nogueiraaaabb`; в истории коммитов также `MarceloPNogueira`). GPL-3.0-or-later.
3. **Этот репозиторий** — форк AURA, приватный, для локальной работы. Изменения этого форка — тоже GPL-3.0-or-later.

## Авторы, которым принадлежит основная работа / Credited authors

Перечислено по README AURA. / As listed in the AURA README.

- **KevinVenancio** / Blinqdoo — исправление белого зерна на окнах и тумана в интерьерах (#55).
- **TrustNo1 / Darner** (GPL-3.0) — освещение без ray tracing, с v1.1.1 в AURA. Код портирован в `crates/larp-hle/src/modules/theme.rs`.
- **iBraga29** (Fluxer) — Aura Launcher (закрытый, не под GPL, распространяется с разрешения).
- **Letilav** — [VISE](https://github.com/letilav0/VISE), опциональный загрузчик модов.
- **Fall3D2** — [Larp-Fall](https://github.com/Fall3D2/Larp-Fall), освещение без RT и интеграция генерации кадров.
- **MrEikka / jaxe** — происхождение кода генерации кадров.
- **port-gellhorn** — патчи инструкций CPU и поток декодирования аудио.
- **ka1qux/clancy-larp**, **skuza-oss/vodka**, **Androtim/MiniXS**, **shadder6/SHADDER**, **SpaYco/OceanDrive**, **gamingwithhomie69/larpcity** — изучены для пейсинга, памяти и фиксов NVIDIA.

## Что добавлено в этом форке / Changes in this fork

Пока ничего, кроме этого файла и заметки в README. Список изменений будет вестись в коммитах.
Nothing yet except this file and a notice in the README. Changes are tracked in commits.

## Важно / Notes

- Репозиторий не содержит файлов игры и не должен их содержать.
- Если бинарники будут распространяться, по GPL исходники должны быть доступны их получателям.
