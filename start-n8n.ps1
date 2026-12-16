$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$repo = Join-Path $workspace 'lumi'
# 原本寫死在組員電腦的 Codex 內建 node / python；改成：有內建就用內建，沒有就用這台電腦安裝的
$bundled = 'C:/Users/NTPU/.cache/codex-runtimes/codex-primary-runtime/dependencies'
$node = Join-Path $bundled 'node/bin/node.exe'
$python = Join-Path $bundled 'python/python.exe'
if (!(Test-Path -LiteralPath $node)) {
    $cmd = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$cmd) { throw '找不到 Node.js，請先安裝 Node.js（LTS 版）再執行。' }
    $node = $cmd.Source
}
if (!(Test-Path -LiteralPath $python)) {
    $cmd = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch 'WindowsApps' } | Select-Object -First 1
    if (!$cmd) { throw '找不到 Python，請先安裝 Python 3 再執行。' }
    $python = $cmd.Source
}
Write-Output "使用 node: $node"
Write-Output "使用 python: $python"
$cli = Join-Path $PSScriptRoot 'n8n-node24/node_modules/n8n/bin/n8n'
$state = Join-Path $PSScriptRoot 'n8n-state'
$publicUrl = 'https://exploring-aerosol-unfair.ngrok-free.dev'
$localUrl = 'http://127.0.0.1:5678'

function Start-LumiTunnel {
    $apiUrl = 'http://127.0.0.1:4040/api/tunnels'
    try { $agent = Invoke-RestMethod $apiUrl -TimeoutSec 2 } catch { $agent = $null }
    if ($agent) {
        if ($agent.tunnels | Where-Object { $_.public_url -eq $publicUrl -and $_.config.addr -eq $localUrl }) {
            Write-Output "ngrok is already forwarding $publicUrl."
            return
        }
        throw 'An ngrok agent is already running with a different tunnel. Check http://127.0.0.1:4040.'
    }

    $ngrok = Get-Command ngrok.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$ngrok) {
        Write-Output '沒有安裝 ngrok：n8n 只能在本機使用，LINE 審核等外部 Webhook 暫時收不到。'
        return
    }
    $process = Start-Process -FilePath $ngrok.Source -ArgumentList "http $localUrl --url=$publicUrl" -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $state 'ngrok.log') -RedirectStandardError (Join-Path $state 'ngrok-error.log')
    for ($attempt = 0; $attempt -lt 30 -and !$process.HasExited; $attempt++) {
        Start-Sleep -Seconds 1
        try { $agent = Invoke-RestMethod $apiUrl -TimeoutSec 2 } catch { $agent = $null }
        if ($agent.tunnels | Where-Object { $_.public_url -eq $publicUrl -and $_.config.addr -eq $localUrl }) {
            Write-Output "ngrok is forwarding $publicUrl."
            return
        }
    }
    throw "ngrok did not open the tunnel. Check the ngrok logs in $state."
}

$listenerPorts = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port
if (($listenerPorts -contains 5678) -and ($listenerPorts -contains 8791)) {
    $health = Invoke-RestMethod "$localUrl/healthz" -TimeoutSec 5
    if ($health.status -ne 'ok') { throw 'The local n8n instance is not healthy.' }
    Start-LumiTunnel
    return
}
foreach ($portToCheck in 5678, 8791) {
    if ($listenerPorts -contains $portToCheck) {
        throw "Port $portToCheck is already in use."
    }
}
New-Item -ItemType Directory -Force $state | Out-Null
$env:N8N_USER_FOLDER = $state
$env:N8N_LISTEN_ADDRESS = '127.0.0.1'
$env:N8N_PORT = '5678'
$env:N8N_HOST = 'localhost'
$env:N8N_DIAGNOSTICS_ENABLED = 'false'
$env:GENERIC_TIMEZONE = 'Asia/Taipei'
$env:WEBHOOK_URL = "$publicUrl/"
$env:N8N_EDITOR_BASE_URL = 'http://localhost:5678/'
$env:N8N_PROXY_HOPS = '1'
$env:PYTHONUTF8 = '1'
$env:PYTHONPATH = Join-Path $PSScriptRoot 'n8n-python-runtime'

if (!(Test-Path -LiteralPath $cli)) { throw 'The local n8n CLI is not installed.' }
if (!(Test-Path -LiteralPath (Join-Path $state 'workflows-imported'))) {
    & $node $cli import:workflow --separate ('--input=' + (Join-Path $repo 'n8n'))
    if ($LASTEXITCODE -ne 0) { throw 'Workflow import failed.' }
    New-Item -ItemType File -Path (Join-Path $state 'workflows-imported') | Out-Null
}
$env:LUMI_JOB_TOKEN = & $python -c "from secrets import token_urlsafe; print(token_urlsafe(32))"
if ($LASTEXITCODE -ne 0 -or !$env:LUMI_JOB_TOKEN) { throw 'Local token generation failed.' }
$credentialFile = Join-Path $state ([Guid]::NewGuid().ToString('N') + '.json')
try {
    $credential = @{
        id = 'LumiLocalJobAuth'
        name = 'lumi 本機工作權杖'
        type = 'httpHeaderAuth'
        data = @{ name = 'X-Lumi-Job-Token'; value = $env:LUMI_JOB_TOKEN }
    }
    [IO.File]::WriteAllText($credentialFile, (ConvertTo-Json -InputObject @($credential) -Depth 4), [Text.UTF8Encoding]::new($false))
    & $node $cli import:credentials ('--input=' + $credentialFile)
    if ($LASTEXITCODE -ne 0) { throw 'Local credential import failed.' }
} finally {
    if (Test-Path -LiteralPath $credentialFile) { Remove-Item -LiteralPath $credentialFile }
}
$env:LUMI_APPROVAL_SHEET_ID = '1gLm84Bk_iQtzSBE9yQAPc2iKM96GsvvOqMyq9qHd3Xc'
Start-Process -FilePath $python -ArgumentList 'src/n8n_jobs.py' -WorkingDirectory $repo -WindowStyle Hidden -RedirectStandardOutput (Join-Path $state 'jobs.log') -RedirectStandardError (Join-Path $state 'jobs-error.log')
Remove-Item Env:LUMI_APPROVAL_SHEET_ID
Remove-Item Env:LUMI_JOB_TOKEN
if ($listenerPorts -notcontains 8765) {
    Start-Process -FilePath $python -ArgumentList 'src/n8n_bridge.py' -WorkingDirectory $repo -WindowStyle Hidden -RedirectStandardOutput (Join-Path $state 'bridge.log') -RedirectStandardError (Join-Path $state 'bridge-error.log')
}
Start-Process -FilePath $node -ArgumentList ('"' + $cli + '" start') -WorkingDirectory $repo -WindowStyle Hidden -RedirectStandardOutput (Join-Path $state 'n8n.log') -RedirectStandardError (Join-Path $state 'n8n-error.log')
Start-LumiTunnel
