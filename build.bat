:: build.bat - compile PrimarySwap.exe with the C# compiler that ships with Windows
:: (.NET Framework 4.x, no SDK required). Must be x64: explorer.exe is 64-bit and
:: the cross-process listview structs have to match.
@echo off
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" (
  echo .NET Framework 4.x compiler not found: %CSC%
  exit /b 1
)
"%CSC%" /nologo /target:winexe /platform:x64 /optimize+ ^
  /win32manifest:"%~dp0src\app.manifest" ^
  /r:System.Management.dll ^
  /out:"%~dp0PrimarySwap.exe" "%~dp0src\PrimarySwap.cs"
if errorlevel 1 exit /b 1
echo built PrimarySwap.exe
