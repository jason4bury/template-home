@echo off
rem Starts a new Home tool from this template: asks for its name, tagline and About-box
rem description, then makes <Home>\<Name>\Source (the repo) and Builds, where <Home> holds _templates.
rem For a private tool (the Private folder beside Home, E:\Created\Private):   "New Home Tool.cmd" -Private
rem The execution-policy bypass applies to this run only; no Windows settings are changed.
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Initialize-Template.ps1" %*
