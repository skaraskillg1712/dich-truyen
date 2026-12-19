@echo off
chcp 65001 >nul
title Day du an Dich Truyen iOS len GitHub de Build file .IPA

echo ==============================================================
echo   CONG CU DAY CODE LEN GITHUB == TU DONG XUAT FILE .IPA IOS
echo ==============================================================
echo.

where git >nul 2>nul
if %ERRORLEVEL% neq 0 (
    echo [LOI] May tinh chua cai Git!
    echo Hay tai va cai Git tai: https://git-scm.com/download/win
    pause
    exit /b 1
)

if not exist ".git" (
    git init
)

git config user.name "skaraskillg1712"
git config user.email "skaraskillg1712@users.noreply.github.com"

git add -A
git commit -m "Update iOS Offline Comic Translator Browser" 2>nul
git branch -M main

for /f "delims=" %%i in ('git remote get-url origin 2^>nul') do set CURRENT_REMOTE=%%i

if "%CURRENT_REMOTE%"=="" (
    set /p REPO_URL="Dan link GitHub Repo vao day roi nhan Enter: "
    if "%REPO_URL%"=="" (
        echo Ban chua nhap link GitHub Repo.
        pause
        exit /b 1
    )
    git remote add origin "%REPO_URL%"
) else (
    echo Dang day code len: %CURRENT_REMOTE%
)

echo.
echo Dang ket noi GitHub... ^(Neu co cua so Dang nhap GitHub hien len, hay bam "Sign in with your browser" nhe!^)
git push -u origin main

if %ERRORLEVEL% neq 0 (
    echo.
    echo [LOI] Chua day duoc len GitHub. Kiem tra lai dang nhap GitHub hoac quyen truy cap Repo!
    pause
    exit /b 1
)

echo.
echo ==============================================================
echo [THANH CONG] Da day code len GitHub!
echo Mo link sau de xem tien trinh xuat file .IPA ^(doi ~2-3 phut^):
echo   https://github.com/skaraskillg1712/dich-truyen/actions
echo ==============================================================
pause
