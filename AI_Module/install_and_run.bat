@echo off
chcp 65001 >nul
echo ================================================
echo   SETUP AI MODULE v4.0 - POS ANOMALY DETECTION
echo ================================================
echo.

python --version >nul 2>&1
if errorlevel 1 (
    echo [LOI] Python chua duoc cai dat!
    pause
    exit /b 1
)

echo [1/4] Cai dat thu vien tu requirements.txt...
pip install -r requirements.txt --quiet
if errorlevel 1 (
    echo [LOI] Cai thu vien that bai!
    pause
    exit /b 1
)

echo [2/4] Sinh du lieu huan luyen v4.0...
python GenerateTrainingData.py
if errorlevel 1 (
    echo [LOI] Sinh du lieu that bai!
    pause
    exit /b 1
)

echo [3/4] Huan luyen mo hinh Random Forest 2 tang...
python train_model.py
if errorlevel 1 (
    echo [LOI] Huan luyen that bai!
    pause
    exit /b 1
)

echo [4/4] Khoi dong API Server (Port 5050)...
python predict_api.py
