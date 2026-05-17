@echo off
chcp 65001 >nul
set "PYFILE=fire_control_server.py"

if not exist "%PYFILE%" (
    echo [错误] 文件不存在: %PYFILE%
    pause
    exit /b 1
)

echo 正在运行 fire_control_server.py ...
python "%PYFILE%"
pause