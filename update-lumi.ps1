# 自動把 lumi 更新成 GitHub 最新版（放在 work 資料夾裡，跟 start-n8n.ps1 同一層）
# GitHub 沒有新版本時什麼都不做；有新版本才：備份 → 下載覆蓋 → 安裝套件 → 重新啟動
$ErrorActionPreference = 'Stop'
$base = Split-Path -Parent $PSScriptRoot
$lumi = Join-Path $base 'lumi'
$repo = 'Linnnj1207/ecommerce-campaign-automation'
$log = Join-Path $PSScriptRoot 'update-lumi.log'
$shaFile = Join-Path $lumi '.github-sha'

function Write-Log($msg) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Write-Output $line
    Add-Content -LiteralPath $log -Value $line -Encoding UTF8
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $latest = (Invoke-RestMethod "https://api.github.com/repos/$repo/commits/main" -UseBasicParsing).sha
    $current = if (Test-Path -LiteralPath $shaFile) { (Get-Content -LiteralPath $shaFile -Raw).Trim() } else { '' }
    if ($latest -eq $current) {
        Write-Log "已經是最新版（$($latest.Substring(0,7))），不用更新。"
        return
    }

    # 1. 備份（用日期命名，只留最近 3 份）
    $backup = Join-Path $base ('lumi-backup-' + (Get-Date -Format 'yyyyMMdd-HHmm'))
    Copy-Item -LiteralPath $lumi -Destination $backup -Recurse -Force
    Get-ChildItem -LiteralPath $base -Directory -Filter 'lumi-backup-2*' | Sort-Object Name -Descending | Select-Object -Skip 3 | Remove-Item -Recurse -Force
    Write-Log "已備份到 $backup"

    # 2. 下載 GitHub 最新版並覆蓋（不動 n8n 資料夾，也不刪你電腦上多出來的檔案）
    $zip = Join-Path $env:TEMP 'lumi-main.zip'
    $tmp = Join-Path $env:TEMP 'lumi-main'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    Invoke-WebRequest "https://github.com/$repo/archive/refs/heads/main.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    $src = Get-ChildItem -LiteralPath $tmp -Directory | Select-Object -First 1
    robocopy $src.FullName $lumi /E /XD n8n /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy 複製失敗（代碼 $LASTEXITCODE）" }
    Write-Log "已更新到 GitHub 最新版（$($latest.Substring(0,7))）"

    # 3. 安裝新套件
    & python -m pip install -q -r (Join-Path $lumi 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'pip 安裝套件失敗' }

    # 4. 重新啟動 n8n、本機程式、ngrok
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'n8n_jobs|n8n_bridge|n8n-node24|ngrok' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-Sleep -Seconds 3
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'start-n8n.ps1')
    Set-Content -LiteralPath $shaFile -Value $latest -Encoding ASCII
    Write-Log '已重新啟動，完成。'
}
catch {
    Write-Log "更新失敗：$($_.Exception.Message)"
    exit 1
}
