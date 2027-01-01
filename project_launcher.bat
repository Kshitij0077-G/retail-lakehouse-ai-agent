@echo off
title Retail Lakehouse Project Launcher
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\project_launcher.ps1"
pause