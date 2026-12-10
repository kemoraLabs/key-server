@echo off
title KEY - Servidor
cd /d C:\SRC\KEY\key_server

rem Copia la clave de administrador al portapapeles (solo hay que pegarla)
powershell -NoProfile -Command "if (Test-Path 'data\admin_key.txt') { (Get-Content 'data\admin_key.txt' -Raw).Trim() | Set-Clipboard }"

rem Si el servidor ya esta encendido, solo abre el panel
powershell -NoProfile -Command "try { Invoke-WebRequest -UseBasicParsing http://localhost:8080/health -TimeoutSec 2 | Out-Null; exit 0 } catch { exit 1 }"
if %errorlevel%==0 (
  start "" http://localhost:8080/admin
  exit /b
)

echo.
echo ===============================================
echo   KEY - Servidor encendido
echo   NO CIERRES ESTA VENTANA mientras uses la app.
echo   Minimizala. Para apagar el servidor: Ctrl+C
echo ===============================================
echo   Tu clave de administrador ya esta copiada:
echo   en el panel solo pega con Ctrl+V.
echo ===============================================
echo.

rem Abre el panel 4 segundos despues, cuando el servidor ya arranco
start "" cmd /c "timeout /t 4 >nul & start http://localhost:8080/admin"

dart run bin/server.dart
pause