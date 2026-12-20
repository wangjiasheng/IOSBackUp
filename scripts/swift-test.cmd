@echo off
call "D:\DEVTOOLS\VisualStudio\BuildTools\Common7\Tools\VsDevCmd.bat" -arch=amd64 -host_arch=amd64 -no_logo >nul
set "TEMP=D:\swift-tmp"
set "TMP=D:\swift-tmp"
cd /d "%~dp0.."
swift test --package-path Packages\PhonoSyncCore --build-system native %*