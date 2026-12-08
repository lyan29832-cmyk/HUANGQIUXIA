@echo off
cd /d "%~dp0"
for %%F in (*.bat) do (
  if /I not "%%~nxF"=="%~nx0" call "%%~fF"
)
