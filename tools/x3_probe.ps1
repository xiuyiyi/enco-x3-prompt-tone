param(
    [string]$Mac = '',
    [string]$BtDll = '',
    [string]$ServiceUuid = '0000079A-D102-11E1-9B23-00025B00A5A5'
)
$ErrorActionPreference = 'Stop'
if (-not $Mac) { throw 'missing -Mac XX:XX:XX:XX:XX:XX' }
if (-not $BtDll) { $BtDll = Join-Path $PSScriptRoot 'lib\InTheHand.Net.Bluetooth.dll' }
if (-not (Test-Path -LiteralPath $BtDll)) { throw "Bluetooth DLL not found: $BtDll (get 32feet.NET / InTheHand.Net.Bluetooth)" }
[System.Reflection.Assembly]::Load([System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $BtDll))) | Out-Null

$addr = [InTheHand.Net.BluetoothAddress]::Parse($Mac)
$uuid = [Guid]$ServiceUuid
$cli = New-Object InTheHand.Net.Sockets.BluetoothClient
Write-Host "connecting $Mac ..."
$cli.Connect($addr, $uuid)
Write-Host "connected=$($cli.Connected)"
$stream = $cli.GetStream()
$stream.ReadTimeout = 300; $stream.WriteTimeout = 5000

$rx = New-Object System.Collections.Generic.List[byte]

function Encode-Leb([int]$n) {
    $o = New-Object System.Collections.Generic.List[byte]
    do { $b = [byte]($n -band 0x7F); $n = $n -shr 7; if ($n -gt 0) { $o.Add([byte]($b -bor 0x80)) } else { $o.Add($b) } } while ($n -gt 0)
    return $o.ToArray()
}

function Send-Opo([int]$cmd, [int]$seq, [byte[]]$payload) {
    $len = 7 + $payload.Length
    $leb = Encode-Leb $len
    $buf = New-Object System.Collections.Generic.List[byte]
    $buf.Add(0xAA)
    foreach ($b in $leb) { $buf.Add($b) }
    $buf.Add(0x00); $buf.Add(0x00)
    $buf.Add([byte]($cmd -band 0xFF)); $buf.Add([byte](($cmd -shr 8) -band 0xFF))
    $buf.Add([byte]$seq)
    $buf.Add([byte]($payload.Length -band 0xFF)); $buf.Add([byte](($payload.Length -shr 8) -band 0xFF))
    foreach ($b in $payload) { $buf.Add($b) }
    $bytes = $buf.ToArray()
    $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
    Write-Host ("TX cmd=0x{0:x4} seq={1} payload={2}" -f $cmd, $seq, (($payload | ForEach-Object { $_.ToString('x2') }) -join ' '))
}

$rseq = 0x80

function Pump([int]$waitMs) {
    $deadline = (Get-Date).AddMilliseconds($waitMs)
    $buf = New-Object byte[] 1024
    while ((Get-Date) -lt $deadline) {
        try { $n = $stream.Read($buf, 0, $buf.Length) } catch { $n = 0 }
        if ($n -gt 0) { for ($i = 0; $i -lt $n; $i++) { $rx.Add($buf[$i]) } }
        # parse complete frames in $rx
        $consumed = 0
        while ($rx.Count -ge 3 -and $rx[0] -eq 0xAA) {
            $len = 0; $shift = 0; $j = 1
            while ($j -lt $rx.Count) {
                $b = $rx[$j]; $len = $len -bor (($b -band 0x7F) -shl $shift); $shift += 7; $j++
                if (($b -band 0x80) -eq 0) { break }
            }
            if (($rx[$j-1] -band 0x80) -ne 0) { break }
            $total = $j + $len
            if ($rx.Count -lt $total) { break }
            $frame = $rx.GetRange(0, $total).ToArray()
            $rx.RemoveRange(0, $total)
            if ($frame.Length -lt 9) { continue }
            $slice = $frame[$j]; $zero = $frame[$j+1]
            if ($slice -ne 0) { Write-Host ("RX slice=0x{0:x2} len={1}" -f $slice, $len); continue }
            $cmd = $frame[$j+2] -bor ($frame[$j+3] -shl 8)
            $seq = $frame[$j+4]
            $plen = $frame[$j+5] -bor ($frame[$j+6] -shl 8)
            $pl = $frame[($j+7)..([Math]::Min($frame.Length-1, $j+6+$plen))]
            $hex = if ($pl) { ($pl | ForEach-Object { $_.ToString('x2') }) -join ' ' } else { '' }
            Write-Host ("RX cmd=0x{0:x4} seq=0x{1:x2} plen={2} payload={3}" -f $cmd, $seq, $plen, $hex)
            if ($cmd -ge 0x0500 -and $cmd -lt 0x0600) {
                # request from buds: answer with cmd|0x8000
                if ($cmd -eq 0x0500) {
                    $t = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                    $tb = [BitConverter]::GetBytes([int]$t)
                    $ans = [byte[]]@(0x00) + $tb
                    Send-Opo ($cmd -bor 0x8000) $seq $ans
                } else {
                    Send-Opo ($cmd -bor 0x8000) $seq ([byte[]]@(0x00))
                }
            }
        }
    }
}

function Wait-Ready {
    Pump 700
}
Wait-Ready

Send-Opo 0x0100 0x01 ([byte[]]@())
Pump 800
Send-Opo 0x0103 0x02 ([byte[]]@())
Pump 800
Send-Opo 0x0105 0x03 ([byte[]]@())
Pump 800
Send-Opo 0x0121 0x04 ([byte[]]@())
Pump 2500

$stream.Close(); $cli.Close()
Write-Host 'done'
