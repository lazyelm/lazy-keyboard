# Restarts Apple Mobile Device Service when it has lost sight of every device,
# which is what makes AltStore say "AltServer could not find this device".
# Runs from a scheduled task every two minutes. Needs the account to have
# start/stop rights on the service (granted once with sc.exe sdset).
param([switch]$Force)

$service = 'Apple Mobile Device Service'
$log = Join-Path $env:LOCALAPPDATA 'LazyKeyboard\phone-watchdog.log'
$stamp = Join-Path $env:LOCALAPPDATA 'LazyKeyboard\last-restart.txt'
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null

function Get-DeviceCount {
    # Ask the service (usbmuxd protocol on 127.0.0.1:27015) which devices it sees.
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $client.ReceiveTimeout = 5000
        $client.Connect('127.0.0.1', 27015)
        $stream = $client.GetStream()
        $plist = '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>' +
                 '<key>MessageType</key><string>ListDevices</string>' +
                 '<key>ClientVersionString</key><string>watchdog</string>' +
                 '<key>ProgName</key><string>watchdog</string>' +
                 '<key>kLibUSBMuxVersion</key><integer>3</integer></dict></plist>'
        $body = [Text.Encoding]::UTF8.GetBytes($plist)
        $header = [BitConverter]::GetBytes([uint32](16 + $body.Length)) +
                  [BitConverter]::GetBytes([uint32]1) +
                  [BitConverter]::GetBytes([uint32]8) +
                  [BitConverter]::GetBytes([uint32]1)
        $stream.Write($header, 0, 16)
        $stream.Write($body, 0, $body.Length)

        $head = New-Object byte[] 16
        $got = 0
        while ($got -lt 16) {
            $n = $stream.Read($head, $got, 16 - $got)
            if ($n -le 0) { return -1 }
            $got += $n
        }
        $length = [BitConverter]::ToUInt32($head, 0) - 16
        $data = New-Object byte[] $length
        $got = 0
        while ($got -lt $length) {
            $n = $stream.Read($data, $got, $length - $got)
            if ($n -le 0) { return -1 }
            $got += $n
        }
        $text = [Text.Encoding]::UTF8.GetString($data)
        return ([regex]::Matches($text, '<key>DeviceID</key>')).Count
    } catch {
        return -1
    } finally {
        if ($client) { $client.Close() }
    }
}

$altServer = 'C:\Program Files (x86)\AltServer\AltServer.exe'

function Restart-AltServer {
    # AltServer keeps stale connections after the Apple service restarts under
    # it, and then the phone reports "AltServer could not be found".
    $running = Get-Process AltServer -ErrorAction SilentlyContinue
    if ($running) {
        try { $running | Stop-Process -Force -ErrorAction Stop } catch { return "AltServer needs admin to close" }
        Start-Sleep -Seconds 2
    }
    if (Test-Path $altServer) { Start-Process $altServer; return "AltServer restarted" }
    return "AltServer not installed at expected path"
}

# AltServer has no autostart of its own: make sure it is up (after a reboot, say).
if (-not (Get-Process AltServer -ErrorAction SilentlyContinue) -and (Test-Path $altServer)) {
    Start-Process $altServer
    Add-Content $log "$(Get-Date -Format s)  AltServer was not running, started it"
}

$count = Get-DeviceCount
if ($count -gt 0 -and -not $Force) { exit 0 }

# Nothing visible. Don't restart more than once every five minutes: if the
# phone is simply away, restarting in a tight loop helps nobody.
if (-not $Force -and (Test-Path $stamp)) {
    $last = (Get-Item $stamp).LastWriteTime
    if ((Get-Date) - $last -lt [TimeSpan]::FromMinutes(5)) { exit 0 }
}

try {
    Restart-Service $service -Force -ErrorAction Stop
    Set-Content $stamp (Get-Date -Format o)
    Start-Sleep -Seconds 8
    $after = Get-DeviceCount
    $alt = Restart-AltServer
    Add-Content $log "$(Get-Date -Format s)  saw $count, restarted, now sees $after; $alt"
} catch {
    Add-Content $log "$(Get-Date -Format s)  saw $count, restart failed: $($_.Exception.Message)"
    exit 1
}

# Keep the log short.
$lines = Get-Content $log -Tail 200
Set-Content $log $lines
