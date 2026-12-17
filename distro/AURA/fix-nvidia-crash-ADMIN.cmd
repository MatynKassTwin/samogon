@echo off
setlocal
rem EN: fixes the 0x887A0005 crash (device removed): NVIDIA shader heap at 1024 MiB. Run once as administrator.
rem PT: corrige o crash 0x887A0005 (perda de dispositivo) da GTX 1660:
rem aumenta o heap de shaders do driver NVIDIA para 1024 MiB (placas de 6 GB).
rem Rode UMA vez: clique com o botao direito > Executar como administrador.
net session >nul 2>&1
if errorlevel 1 (
    echo Clique com o botao direito neste arquivo e escolha "Executar como administrador".
    echo Right-click this file and choose "Run as administrator".
    pause
    exit /b 1
)

rem EN: this window is elevated: only run the exe inside this package folder, and show its SHA-256 first.
rem PT: esta janela esta elevada: so roda o exe dentro desta pasta do pacote e mostra o SHA-256 antes.
set "AURA_EXE=%~dp0bin\aura.exe"
if not exist "%AURA_EXE%" (
    echo ERRO / ERROR: bin\aura.exe nao encontrado nesta pasta / not found in this folder.
    pause
    exit /b 1
)
for %%I in ("%AURA_EXE%") do (
    set "AURA_EXE_DIR=%%~dpI"
    set "AURA_EXE=%%~fI"
)
if /i not "%AURA_EXE_DIR%"=="%~dp0bin\" (
    echo ERRO / ERROR: o executavel nao esta na pasta do pacote / the executable is not inside the package folder.
    pause
    exit /b 1
)
set "AURA_SHA="
for /f "skip=1 delims=" %%H in ('certutil -hashfile "%AURA_EXE%" SHA256 ^| findstr /v /c:"hash" /c:"CertUtil"') do if not defined AURA_SHA set "AURA_SHA=%%H"
set "AURA_SHA=%AURA_SHA: =%"
echo.
echo EN: about to run as administrator:
echo PT: vai rodar como administrador:
echo   "%AURA_EXE%"
echo   SHA-256: %AURA_SHA%
echo EN: compare this SHA-256 with the one in the release notes. If it differs, press N.
echo PT: compare este SHA-256 com o das notas da versao. Se for diferente, aperte N.
choice /c SYN /n /m "Continuar / Continue? [S/Y = sim/yes, N = nao/no]: "
if errorlevel 3 exit /b 1

"%AURA_EXE%" nv-profile --mb 1024
echo.
echo Conferindo:
"%AURA_EXE%" nv-profile
echo.
echo Pronto. Agora abra o aura.cmd normalmente (sem administrador).
pause
