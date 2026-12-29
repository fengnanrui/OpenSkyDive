@echo off
setlocal
pushd "%~dp0" || exit /b 1
set NET=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
set OUT=..\..\.build\ports
if not exist "%OUT%" mkdir "%OUT%"
set REFS=/r:Microsoft.CSharp.dll /r:System.Security.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /r:"%NET%\WPF\WindowsBase.dll" /r:"%NET%\WPF\UIAutomationClient.dll" /r:"%NET%\WPF\UIAutomationTypes.dll" /r:"%NET%\WPF\System.Speech.dll" /resource:..\shared\instructions.txt,instructions /resource:..\shared\finder.txt,finder /resource:..\shared\reader.txt,reader /resource:..\shared\inspect.txt,inspect /resource:..\shared\pick.txt,pick /resource:..\shared\unsafe-pick.txt,unsafe-pick /resource:..\shared\route.txt,route /resource:..\shared\restricted.txt,restricted
rem Use the 32-bit speech stack. The ARM64 framework recognizer can crash in
rem native code during decoding. The UIA target can still be a 64-bit app.
"%NET%\csc.exe" /nologo /codepage:65001 /platform:x86 /optimize /target:winexe /out:"%OUT%\OpenSkyDive.exe" %REFS% AssemblyInfo.cs Agent.cs Launch.cs Desktop.cs Reading.cs Planner.cs Profile.cs Visual.cs
if errorlevel 1 exit /b 1
"%NET%\csc.exe" /nologo /codepage:65001 /optimize /target:winexe /out:"%OUT%\OpenSkyDive-Setup.exe" /resource:"%OUT%\OpenSkyDive.exe",application /r:System.Windows.Forms.dll /r:Microsoft.CSharp.dll AssemblyInfo.cs Setup.cs
if errorlevel 1 exit /b 1
start "" /wait "%OUT%\OpenSkyDive-Setup.exe" --verify
if errorlevel 1 exit /b 1
if "%1"=="test" (
  "%NET%\csc.exe" /nologo /codepage:65001 /platform:x86 /target:exe /main:OpenSkyDive.Checks /out:"%OUT%\Checks.exe" %REFS% AssemblyInfo.cs Agent.cs Launch.cs Desktop.cs Reading.cs Planner.cs Profile.cs Visual.cs Checks.cs
  if errorlevel 1 exit /b 1
  "%OUT%\Checks.exe"
  if errorlevel 1 exit /b 1
)
popd
