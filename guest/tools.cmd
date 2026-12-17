@echo off
rem MoltenVM Tools: drivers, 3D graphics, and the helper for copy and paste and text size.
rem "/auto" is how Windows Setup runs it by itself; people just double-click it.
setlocal
rem Windows Setup already runs this with full rights, and "fltmc" works before the network services start.
fltmc >nul 2>&1
if errorlevel 1 if /i not "%~1"=="/auto" (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
title MoltenVM Tools
echo Installing MoltenVM Tools. The screen may flicker for a moment...
set "LOG=%SystemRoot%\Temp\moltenvm-tools.log"
set "DST=%ProgramFiles%\MoltenVM"
echo %DATE% %TIME% start %1 >"%LOG%"
mkdir "%DST%" 2>nul

pnputil /add-driver "%~dp0$WinPEDriver$\*.inf" /subdirs /install >>"%LOG%" 2>&1

rem Clipboard, text size, and telling the Mac app that Windows is ready.
rem "net stop" waits until the old copy has really stopped, so the file can be replaced.
net stop MoltenVMTools >>"%LOG%" 2>&1
taskkill /f /im MoltenVMTools.exe >>"%LOG%" 2>&1
ping -n 2 127.0.0.1 >nul
copy /y "%~dp0MoltenVM\MoltenVMTools.exe" "%DST%\" >>"%LOG%" 2>&1
rem The old copy may have been lending its pointer to the Mac when it was ended.
"%DST%\MoltenVMTools.exe" giveback
sc create MoltenVMTools binPath= "\"%DST%\MoltenVMTools.exe\" service" start= auto DisplayName= "MoltenVM Tools" >>"%LOG%" 2>&1
sc failure MoltenVMTools reset= 60 actions= restart/2000/restart/10000/restart/60000 >>"%LOG%" 2>&1
sc start MoltenVMTools >>"%LOG%" 2>&1
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" /v MoltenVMTools /t REG_SZ /d "\"%DST%\MoltenVMTools.exe\"" /f >>"%LOG%" 2>&1

rem Display last: it is the part that makes the screen flicker.
if exist "%~dp0Display3D\viogpu3d\viogpu3d.inf" (
    rem Remove the old 2D resize service, but only if that is the one registered: the 3D driver
    rem brings its own service with the same name.
    sc qc vgpusrv 2>nul | find /i "%DST%\vgpusrv.exe" >nul && (
        net stop vgpusrv >>"%LOG%" 2>&1
        sc delete vgpusrv >>"%LOG%" 2>&1
        taskkill /f /im viogpuap.exe >>"%LOG%" 2>&1
    )
    pnputil /add-driver "%~dp0Display3D\viogpu3d\viogpu3d.inf" /install >>"%LOG%" 2>&1
) else (
    pnputil /add-driver "%~dp0Display\*.inf" /subdirs /install >>"%LOG%" 2>&1
    copy /y "%~dp0Display\viogpudo\vgpusrv.exe" "%DST%\" >>"%LOG%" 2>&1
    copy /y "%~dp0Display\viogpudo\viogpuap.exe" "%DST%\" >>"%LOG%" 2>&1
    "%DST%\vgpusrv.exe" -i >>"%LOG%" 2>&1
    net start vgpusrv >>"%LOG%" 2>&1
)
echo %DATE% %TIME% done >>"%LOG%"
if /i "%~1"=="/auto" exit /b 0

rem Explorer starts it without administrator rights, like the next sign-in will.
explorer.exe "%DST%\MoltenVMTools.exe"
echo.
echo Done. Restart Windows once to finish.
timeout /t 6 >nul
