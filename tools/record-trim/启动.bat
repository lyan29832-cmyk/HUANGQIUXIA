@echo off
chcp 65001 >nul
cd /d "%~dp0"
title 记录查阅副本
where py >nul 2>nul
if %errorlevel%==0 (
  py -3 "%~dp0记录首末页去除.py"
  goto end
)
where python >nul 2>nul
if %errorlevel%==0 (
  python "%~dp0记录首末页去除.py"
  goto end
)
echo 未找到 Python。请到 https://www.python.org/downloads/ 安装 Python 3，安装时勾选 Add python.exe to PATH。
pause
goto done
:end
echo.
echo 程序已退出。
pause
:done
