<#
.SYNOPSIS
    佛山大学校园网自动登录。
.DESCRIPTION
    先探测网络是否被 eportal 劫持；被劫持则从重定向地址取出 queryString，
    向 eportal 申请 RSA 公钥并加密密码后登录，无需手工抓取浏览器 Cookie。
#>
[CmdletBinding()]
param(
    [ValidateSet('Login', 'Install', 'Uninstall', 'Status')]
    [string]$Action = 'Login'
)

$ErrorActionPreference = 'Stop'

$BaseDir    = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ConfigPath = Join-Path $BaseDir 'config.ini'
$LogDir     = Join-Path $BaseDir 'logs'
$LogPath    = Join-Path $LogDir 'login.log'
$TaskName   = 'FosuNetLogin'
$PortalHost = '10.10.9.4'
$ProbeUrl   = 'http://www.msftconnecttest.com/redirect'
$UserAgent  = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try {
        if (-not (Test-Path $LogDir)) {
            New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
        }
        if ((Test-Path $LogPath) -and ((Get-Item $LogPath).Length -gt 1MB)) {
            Move-Item $LogPath (Join-Path $LogDir 'login.log.1') -Force
        }
        # 用无 BOM 的 UTF-8 追加，避免日志首行出现 BOM 干扰 tail/grep
        [System.IO.File]::AppendAllText($LogPath, $line + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        # 日志写入失败不应阻断登录流程
    }
    # 用 Write-Host 而非 Write-Output，避免日志混进调用方的返回值
    Write-Host $line
}

function Read-Config {
    if (-not (Test-Path $ConfigPath)) {
        throw "未找到配置文件：$ConfigPath（请复制 config.example.ini 为 config.ini 并填写账号密码）"
    }
    $cfg = @{}
    foreach ($line in (Get-Content -Path $ConfigPath -Encoding UTF8)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#') -or $t.StartsWith(';')) { continue }
        $eq = $t.IndexOf('=')
        if ($eq -lt 1) { continue }
        $cfg[$t.Substring(0, $eq).Trim()] = $t.Substring($eq + 1).Trim()
    }
    return $cfg
}

function Invoke-Portal {
    param(
        [string]$Url,
        [string]$Method = 'GET',
        [string]$Body,
        [switch]$NoRedirect
    )
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method            = $Method
    $req.Timeout           = 10000
    $req.ReadWriteTimeout  = 10000
    $req.Proxy             = $null
    $req.UserAgent         = $UserAgent
    if ($NoRedirect) { $req.AllowAutoRedirect = $false }
    if ($Method -eq 'POST') {
        $req.ContentType = 'application/x-www-form-urlencoded; charset=UTF-8'
        $req.Referer     = "http://$PortalHost/eportal/index.jsp"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $req.ContentLength = $bytes.Length
        $stream = $req.GetRequestStream()
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Close()
    }
    try {
        $resp = $req.GetResponse()
    } catch [System.Net.WebException] {
        if ($null -eq $_.Exception.Response) { throw }
        $resp = $_.Exception.Response
    }
    try {
        $text = ''
        $stream = $resp.GetResponseStream()
        if ($null -ne $stream) {
            $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
            $text = $reader.ReadToEnd()
            $reader.Close()
        }
        return [pscustomobject]@{
            StatusCode = [int]$resp.StatusCode
            Location   = $resp.Headers['Location']
            Body       = $text
        }
    } finally {
        $resp.Close()
    }
}

function Get-QueryValue {
    param([string]$QueryString, [string]$Name)
    foreach ($pair in ($QueryString -split '&')) {
        $kv = $pair -split '=', 2
        if ($kv[0] -eq $Name) { return $kv[1] }
    }
    return $null
}

# eportal 的前端 JS 用的是无填充裸 RSA 分块加密，不是标准 RSA padding，
# 这里按 security.js 的 RSAUtils.encryptedString 逐位复刻。
function ConvertTo-EportalCipher {
    param([string]$Plain, [string]$ModulusHex, [string]$ExponentHex)

    $m = [System.Numerics.BigInteger]::Parse('0' + $ModulusHex, [System.Globalization.NumberStyles]::HexNumber)
    $e = [System.Numerics.BigInteger]::Parse('0' + $ExponentHex, [System.Globalization.NumberStyles]::HexNumber)

    # chunkSize = 2 * biHighIndex(m)，即模数最高非零 16 位分组下标的两倍
    $high = [int][Math]::Ceiling($ModulusHex.Length / 4.0) - 1
    while ($high -gt 0) {
        $len   = [Math]::Min(4, $ModulusHex.Length - $high * 4)
        $start = [Math]::Max(0, $ModulusHex.Length - (($high + 1) * 4))
        if ([Convert]::ToInt32($ModulusHex.Substring($start, $len), 16) -ne 0) { break }
        $high--
    }
    $chunkSize = 2 * $high

    $codes = New-Object 'System.Collections.Generic.List[int]'
    foreach ($ch in $Plain.ToCharArray()) { $codes.Add([int]$ch) }
    while ($codes.Count % $chunkSize -ne 0) { $codes.Add(0) }

    $blocks = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt $codes.Count; $i += $chunkSize) {
        $block = [System.Numerics.BigInteger]::Zero
        for ($j = 0; $j -lt $chunkSize / 2; $j++) {
            $digit = $codes[$i + 2 * $j] + ($codes[$i + 2 * $j + 1] -shl 8)
            if ($digit -ne 0) {
                $block = $block + ([System.Numerics.BigInteger]$digit -shl (16 * $j))
            }
        }
        # ToString('x') 会补一个前导零，biToHex 不会，去掉后再按 4 个十六进制位对齐
        $raw = [System.Numerics.BigInteger]::ModPow($block, $e, $m).ToString('x').TrimStart([char]'0')
        if ($raw.Length -eq 0) { $raw = '0' }
        $blocks.Add($raw.PadLeft([int][Math]::Ceiling($raw.Length / 4.0) * 4, '0'))
    }
    return ($blocks -join ' ')
}

function Encode-Twice {
    param([string]$Value)
    return [uri]::EscapeDataString([uri]::EscapeDataString($Value))
}

function Invoke-Login {
    $cfg = Read-Config
    if ([string]::IsNullOrWhiteSpace($cfg['USERID']) -or [string]::IsNullOrWhiteSpace($cfg['PASSWORD'])) {
        throw 'config.ini 中 USERID 或 PASSWORD 为空'
    }

    $probe = Invoke-Portal -Url $ProbeUrl -NoRedirect
    if (-not ($probe.Location -and $probe.Location -match $PortalHost)) {
        Write-Log '网络正常，无需登录'
        return 0
    }

    $mark = $probe.Location.IndexOf('?')
    if ($mark -lt 0) { throw "重定向地址缺少 queryString：$($probe.Location)" }
    $queryString = $probe.Location.Substring($mark + 1)
    Write-Log '检测到未登录，开始认证'

    $infoResp = Invoke-Portal -Url "http://$PortalHost/eportal/InterFace.do?method=pageInfo" -Method 'POST' `
        -Body ('queryString=' + [uri]::EscapeDataString($queryString))
    $info = $infoResp.Body | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace($info.publicKeyModulus)) {
        throw 'pageInfo 未返回 RSA 公钥'
    }

    $mac = Get-QueryValue -QueryString $queryString -Name 'mac'
    if ([string]::IsNullOrWhiteSpace($mac)) { $mac = '111111111' }

    $plain = '{0}>{1}' -f $cfg['PASSWORD'], $mac
    $reversed = -join ([char[]]$plain)[-1..-$plain.Length]
    $cipher = ConvertTo-EportalCipher -Plain $reversed -ModulusHex $info.publicKeyModulus -ExponentHex $info.publicKeyExponent

    $body = 'userId={0}&password={1}&service={2}&queryString={3}&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=true' -f `
        (Encode-Twice $cfg['USERID']), (Encode-Twice $cipher), (Encode-Twice $cfg['SERVICE']), (Encode-Twice $queryString)

    $loginResp = Invoke-Portal -Url "http://$PortalHost/eportal/InterFace.do?method=login" -Method 'POST' -Body $body
    $result = $loginResp.Body | ConvertFrom-Json
    if ($result.result -eq 'success') {
        Write-Log "登录成功：$($cfg['USERID'])"
        return 0
    }
    Write-Log "登录失败：$($result.message)" 'ERROR'
    return 1
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-TaskInterval {
    param($Config)
    $minutes = 5
    if ($Config['INTERVAL'] -match '^\d+$') { $minutes = [int]$Config['INTERVAL'] }
    if ($minutes -lt 1 -or $minutes -gt 1440) {
        throw 'config.ini 中的 INTERVAL 必须是 1-1440 之间的整数（单位：分钟）'
    }
    return $minutes
}

function Install-Task {
    $cfg = Read-Config
    if ($cfg['AUTO_LOGIN'] -ne '1') {
        throw 'config.ini 中 AUTO_LOGIN 不为 1，已拒绝安装后台任务'
    }
    if (-not (Test-Administrator)) {
        throw '安装后台任务需要管理员权限，请右键以管理员身份运行'
    }
    $minutes = Get-TaskInterval $cfg
    $action    = New-ScheduledTaskAction -Execute (Join-Path $BaseDir 'login.bat') -WorkingDirectory $BaseDir
    $trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $minutes)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null
    Write-Log "已安装后台任务 $TaskName，每 $minutes 分钟检测一次（SYSTEM 身份运行，无窗口）"
}

function Uninstall-Task {
    if (-not (Test-Administrator)) {
        throw '删除后台任务需要管理员权限，请右键以管理员身份运行'
    }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log "已删除后台任务 $TaskName"
}

function Show-TaskStatus {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $task) {
        Write-Host "后台任务 $TaskName 未安装"
        return
    }
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host "后台任务 $TaskName：状态=$($task.State)，上次运行=$($info.LastRunTime)，下次运行=$($info.NextRunTime)，上次结果=$($info.LastTaskResult)"
}

$code = 0
try {
    switch ($Action) {
        'Install'   { Install-Task }
        'Uninstall' { Uninstall-Task }
        'Status'    { Show-TaskStatus }
        default     { $code = Invoke-Login }
    }
} catch {
    Write-Log $_.Exception.Message 'ERROR'
    $code = 1
}

# 任务计划以 SYSTEM 身份在会话 0 中运行，此时 UserInteractive 为 false，不能停留；
# 交互式运行时停住以便查看结果。
if ([Environment]::UserInteractive -and -not $env:FOSU_NO_PAUSE) {
    Write-Host ''
    Read-Host '按回车键关闭'
}
exit $code
