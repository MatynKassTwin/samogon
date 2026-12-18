# Сборка пакета

Пакет AURA собирается скриптами из `tools/package/` (PowerShell 5.1).

## 1. Собрать пакет из готового exe

```powershell
.\tools\package\make-package.ps1 -Exe D:\путь\aura.exe -Out D:\pkg -Redist D:\redist `
    -ChanceScaleModel D:\model\chancescale_fast.csfr -Cache D:\cache-seed
```

- Результат: папка `D:\pkg\AURA` (скрипты, README, лаунчер, options.ini, данные из `distro/AURA`, exe как `bin\aura.exe`).
- Обязателен только `-Exe` и `-Out`. `-Redist`, `-ChanceScaleModel` (кладётся в `bin\chancescale`) и `-Cache` (кладётся в `cache`) необязательны.
- Скрипт проверяет, что exe 64-битный (PE32+) и не установщик.
- Если `Out` не пуста, скрипт откажется работать; с `-Force` заменит только папку `AURA` внутри.
- `-WhatIf` покажет, что будет сделано, ничего не записывая.
- В пакете появится `BUILD.txt`: коммит, SHA-256 exe, размеры, какие redistributable есть и что отключается без недостающих.

## 2. Получить redistributable (один раз)

```powershell
.\tools\package\get-redist.ps1            # только покажет, что и откуда скачает
.\tools\package\get-redist.ps1 -Yes       # скачает около 326 МБ
```

Берётся официальный релиз `nogueiraaaabb/aura`, файл `AURA-v1.1.2-NVIDIA-windows.zip` и его `SHA256SUMS.txt`.
Сумма проверяется, при несовпадении скрипт останавливается. Важно: `SHA256SUMS.txt` лежит в том же релизе, что и архив, поэтому проверка защищает от повреждённой загрузки, но не от подмены самого релиза. Из архива копируются только папки `fsr`, `D3D12`, `xess`, `dlss`
из `bin` (по умолчанию в `.\redist`); `aura.exe` и скрипты из архива не берутся и ничего из архива не запускается.
Параметры: `-Work` (куда качать, по умолчанию на D:), `-Out`, `-Proxy`.

Затем передайте папку в `make-package.ps1 -Redist`.

## Что даёт каждая папка

| Папка | Что даёт |
|---|---|
| `fsr` | масштабирование картинки AMD FSR |
| `D3D12` | Agility SDK: буферные представления (buffer views) нового D3D12 |
| `xess` | масштабирование Intel XeSS |
| `dlss` | масштабирование NVIDIA DLSS; на GTX 16xx не работает (нужен RTX) |