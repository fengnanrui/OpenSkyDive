@echo off
setlocal
pushd "%~dp0" || exit /b 1
set NET=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
set OUT=..\..\.build\ports
if not exist "%OUT%" mkdir "%OUT%"
set REFS=/r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /r:"%NET%\WPF\WindowsBase.dll" /r:"%NET%\WPF\UIAutomationClient.dll" /r:"%NET%\WPF\UIAutomationTypes.dll" /r:"%NET%\WPF\System.Speech.dll" /resource:..\shared\instructions.txt,instructions
"%NET%\csc.exe" /nologo /codepage:65001 /optimize /target:winexe /out:"%OUT%\OpenSkyDive.exe" %REFS% Agent.cs Desktop.cs Planner.cs
if errorlevel 1 exit /b 1
if "%1"=="test" (
  "%NET%\csc.exe" /nologo /codepage:65001 /target:exe /main:OpenSkyDive.Checks /out:"%OUT%\Checks.exe" %REFS% Agent.cs Desktop.cs Planner.cs Checks.cs
  if errorlevel 1 exit /b 1
  "%OUT%\Checks.exe"
  if errorlevel 1 exit /b 1
)
popd
