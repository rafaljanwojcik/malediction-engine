@echo off
rem Installs the Malediction Hard opponent (malediction.mcpb) into the Claude desktop app on Windows.
rem The Windows Claude app registers no file type, so a double-click on the .mcpb does nothing there:
rem this file hands it to the app by the app's own launch name. Keep it in the same folder as malediction.mcpb.
setlocal
set "BUNDLE=%~dp0malediction.mcpb"
if not exist "%BUNDLE%" (
    echo.
    echo  malediction.mcpb was not found next to this file.
    echo  Download both files from the release page into the same folder, then run this again:
    echo  https://github.com/rafaljanwojcik/malediction-engine/releases
    echo.
    pause
    exit /b 1
)
where claude-desktop.exe >nul 2>nul
if errorlevel 1 (
    echo.
    echo  The Claude desktop app was not found.
    echo  Install it from https://claude.ai/download, start it once, then run this again.
    echo.
    pause
    exit /b 1
)
echo Opening the installer in the Claude app. Click Install there.
start "" claude-desktop.exe "%BUNDLE%"
exit /b 0
