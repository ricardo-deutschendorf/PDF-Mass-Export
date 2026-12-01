@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0export_dcaPdfFromTeamcenter.ps1"
set "EXIT_CODE=%ERRORLEVEL%"
echo.
echo Exportacao finalizada. Pressione qualquer tecla para fechar esta janela.
pause >nul
exit /b %EXIT_CODE%
