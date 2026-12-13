@echo off
chcp 65001 >nul
setlocal
title Fosu Campus Network Auto Login

set "SCRIPT=%~dp0login.ps1"
set "ACTION=Login"

if /i "%~1"=="install"   ( set "ACTION=Install"   & goto :elevate )
if /i "%~1"=="uninstall" ( set "ACTION=Uninstall" & goto :elevate )
if /i "%~1"=="status"    ( set "ACTION=Status"    & goto :elevate )

:run
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Action %ACTION%
exit /b %errorlevel%

:: The task runs as SYSTEM, so installing, removing and inspecting it all need administrator rights
:elevate
net session >nul 2>&1
if %errorlevel% equ 0 goto :run
echo Administrator rights required, requesting elevation...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%~1' -Verb RunAs"
exit /b
