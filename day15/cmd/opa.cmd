@echo off
rem opa.cmd: run OPA from its container on the CURRENT folder, as if opa.exe were installed.
rem   opa eval --format pretty -d day-15-guard-rails-and-opa/policies ...
rem Put this folder on PATH once per Command Prompt window:
rem   set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day15\cmd
rem The folder you are in is mounted at /w, so paths you give opa are relative to it, with forward slashes.
rem -i keeps stdin open, so you can pipe an input document in (--stdin-input).
docker run --rm -i -v "%CD%:/w" -w /w openpolicyagent/opa:1.0.0 %*
exit /b %ERRORLEVEL%
