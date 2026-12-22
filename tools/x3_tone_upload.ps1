param(
    [string]$File = '',
    [switch]$Send,
    [int]$ThemeId = 0,
    [string]$ToneName = '',
    [int]$DeviceType = 4,
    [int]$ChunkSize = 4560,
    [int]$BlockSize = 36480,
    [int]$FrameSize = 660,
    [int]$SeqStart = 0x4D,
    [string]$Mac = '',
    [string]$BtDll = '',
    [string]$ServiceUuid = '0000079A-D102-11E1-9B23-00025B00A5A5'
)
$ErrorActionPreference = 'Stop'
if (-not $File) { throw 'missing -File <pack.bin>' }
if (-not $ToneName) { $ToneName = 'custom' }
if ($Send -and -not $Mac) { throw 'missing -Mac XX:XX:XX:XX:XX:XX' }
if (-not $BtDll) { $BtDll = Join-Path $PSScriptRoot 'lib\InTheHand.Net.Bluetooth.dll' }
if (-not (Test-Path -LiteralPath $BtDll)) { throw "Bluetooth DLL not found: $BtDll (get 32feet.NET / InTheHand.Net.Bluetooth)" }
[System.Reflection.Assembly]::Load([System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $BtDll))) | Out-Null

# ---------- OPKG section payload ----------
$all = [System.IO.File]::ReadAllBytes($File)
if ($all[0] -ne 0x4F -or $all[1] -ne 0x50 -or $all[2] -ne 0x4B -or $all[3] -ne 0x47) { throw 'not OPKG' }
$hlen = [BitConverter]::ToUInt32($all, 5)
$hdrEnd = 9 + [int]$hlen
$secCount = [int]$all[54]
$pos = $hdrEnd
$sections = @()
for ($i = 0; $i -lt $secCount; $i++) {
    $slen = [BitConverter]::ToUInt32($all, $pos); $pos += 4
    $s = [byte[]]::new($slen)
    [Array]::Copy($all, $pos, $s, 0, $slen); $pos += [int]$slen
    $nameEnd = 1
    while ($nameEnd -lt 33 -and $s[$nameEnd] -ne 0) { $nameEnd++ }
    $name = [System.Text.Encoding]::UTF8.GetString($s, 1, $nameEnd - 1)
    $sizeCompress = [BitConverter]::ToUInt32($s, 60)
    $sizeRaw = [BitConverter]::ToUInt32($s, 64)
    $offset = [BitConverter]::ToUInt32($s, 100)
    $sections += [pscustomobject]@{ Id = [int]$s[0]; Name = $name; Size = [int]$sizeCompress; SizeRaw = [int]$sizeRaw; Offset = [int]$offset; Raw = $s }
}
$sec = $sections[0]
$p = [byte[]]::new($sec.Size)
[Array]::Copy($all, $sec.Offset, $p, 0, $sec.Size)
Add-Type -TypeDefinition @'
public static class Crc32Ops {
    static uint[] T;
    static Crc32Ops() {
        T = new uint[256];
        for (uint i = 0; i < 256; i++) {
            uint c = i;
            for (int k = 0; k < 8; k++) c = ((c & 1) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            T[i] = c;
        }
    }
    public static uint Compute(byte[] data, int offset, int len) {
        uint c = 0xFFFFFFFFu;
        for (int i = 0; i < len; i++) c = T[(c ^ data[offset + i]) & 0xFF] ^ (c >> 8);
        return c ^ 0xFFFFFFFFu;
    }
}
'@
$fileCrc = [Crc32Ops]::Compute($all, 0, $all.Length)

Write-Host ("file={0} len={1} crc32=0x{2:x8} opkgSections={3} section='{4}' payloadLen={5}" -f (Split-Path $File -Leaf), $all.Length, $fileCrc, $sections.Count, $sec.Name, $p.Length)
Write-Host ("themeId={0} name='{1}' deviceType={2} chunk={3} block={4} frame={5}" -f $ThemeId, $ToneName, $DeviceType, $ChunkSize, $BlockSize, $FrameSize)

# ---------- frame building ----------
function Get-Varint([int]$v) {
    $o = New-Object System.Collections.Generic.List[byte]
    do { $b = [byte]($v -band 0x7F); $v = $v -shr 7; if ($v -gt 0) { $o.Add([byte]($b -bor 0x80)) } else { $o.Add($b) } } while ($v -gt 0)
    return $o.ToArray()
}
function Get-PacketBytes([int]$cmd, [int]$seq, [byte[]]$payload) {
    $o = New-Object System.Collections.Generic.List[byte]
    $o.Add([byte]($cmd -band 0xFF)); $o.Add([byte](($cmd -shr 8) -band 0xFF))
    $o.Add([byte]$seq)
    $o.Add([byte]($payload.Length -band 0xFF)); $o.Add([byte](($payload.Length -shr 8) -band 0xFF))
    foreach ($b in $payload) { $o.Add($b) }
    return $o.ToArray()
}
function Get-Frames([byte[]]$data, [int]$frameSize) {
    $frames = New-Object System.Collections.Generic.List[object]
    $varint2 = (Get-Varint ($data.Length + 2)).Length
    $fragmented = (1 + $varint2 + 2 + $data.Length) -gt $frameSize
    $p0 = 0; $fsn = 0
    while ($p0 -lt $data.Length) {
        if ($fragmented) { $overhead = 3 } else { $overhead = 2 }
        $size = [Math]::Min($data.Length - $p0, $frameSize - $overhead - 2)
        while ((1 + (Get-Varint ($size + $overhead)).Length + $overhead + $size) -gt $frameSize) { $size-- }
        if ($fsn -ge 256) { throw 'too many fragments' }
        $control = if (-not $fragmented) { 0 } elseif ($p0 -eq 0) { 1 } elseif ($p0 + $size -eq $data.Length) { 3 } else { 2 }
        $o = New-Object System.Collections.Generic.List[byte]
        $o.Add(0xAA)
        foreach ($b in (Get-Varint ($size + $overhead))) { $o.Add($b) }
        $o.Add([byte]$control); $o.Add(0x00)
        if ($fragmented) { $o.Add([byte]$fsn); $fsn++ }
        for ($i = $p0; $i -lt $p0 + $size; $i++) { $o.Add($data[$i]) }
        $frames.Add($o.ToArray())
        $p0 += $size
    }
    return ,$frames
}

# ---------- packet plan ----------
$syncRng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
$token = [byte[]]::new(4)
$syncRng.GetBytes($token)
$plan = New-Object System.Collections.Generic.List[object]
function Add-Plan([int]$cmd, [byte[]]$payload, [string]$label) {
    $script:plan.Add([pscustomobject]@{ Cmd = $cmd; Payload = $payload; Label = $label })
}
$sumCompress = 0
foreach ($sx in $sections) { $sumCompress += $sx.Size }
$pkgType = [int]$all[9]
$pkgHashId = [int]$all[46]
$syncPayload = [byte[]]@(0, 0, 0, 0, [byte]$DeviceType, [byte]($sumCompress -band 0xFF))
Add-Plan 0x0300 $syncPayload 'SYNC'
$sp = New-Object System.Collections.Generic.List[byte]
$sp.Add([byte]$DeviceType); $sp.Add(0)
foreach ($b in [BitConverter]::GetBytes([uint32]$sec.Size)) { $sp.Add($b) }
$sp.Add([byte]$pkgType)
foreach ($b in [BitConverter]::GetBytes([uint32]$sec.SizeRaw)) { $sp.Add($b) }
foreach ($b in [BitConverter]::GetBytes([uint32]$sec.Id)) { $sp.Add($b) }
foreach ($b in [BitConverter]::GetBytes([uint32]$pkgHashId)) { $sp.Add($b) }
for ($k = 68; $k -le 99; $k++) { $sp.Add($sec.Raw[$k]) }
for ($k = 33; $k -le 35; $k++) { $sp.Add($sec.Raw[$k]) }
for ($k = 36; $k -le 59; $k++) { $sp.Add($sec.Raw[$k]) }
for ($k = 1; $k -le 32; $k++) { $sp.Add($sec.Raw[$k]) }
for ($k = 104; $k -le 135; $k++) { $sp.Add($sec.Raw[$k]) }
Add-Plan 0x0301 $sp.ToArray() 'START'
for ($block = 0; $block -lt $p.Length; $block += $BlockSize) {
    $end = [Math]::Min($p.Length, $block + $BlockSize)
    $blockBytes = New-Object System.Collections.Generic.List[byte]
    for ($off = $block; $off -lt $end; $off += $ChunkSize) {
        $sz = [Math]::Min($ChunkSize, $end - $off)
        $chunk = [byte[]]::new($sz)
        [Array]::Copy($p, $off, $chunk, 0, $sz)
        foreach ($b in $chunk) { $blockBytes.Add($b) }
        $pl = [byte[]]([BitConverter]::GetBytes([uint32]$off) + $chunk)
        Add-Plan 0x0302 $pl ("DATA off=$off len=$sz")
    }
    $bb = $blockBytes.ToArray()
    $crc = [Crc32Ops]::Compute($bb, 0, $bb.Length)
    Add-Plan 0x0303 ([byte[]]([BitConverter]::GetBytes([uint32]$block) + [BitConverter]::GetBytes([uint32]$crc))) "VERIFY block=$block crc=0x$('{0:x8}' -f $crc)"
}
Add-Plan 0x0304 ([byte[]]@()) 'VALIDATE'
Add-Plan 0x0306 ([byte[]]@()) 'COMMIT'
$nameBytes = [System.Text.Encoding]::UTF8.GetBytes($ToneName)
$apply = New-Object System.Collections.Generic.List[byte]
foreach ($b in [BitConverter]::GetBytes([uint32]$ThemeId)) { $apply.Add($b) }
foreach ($b in [BitConverter]::GetBytes([uint32]$all.Length)) { $apply.Add($b) }
foreach ($b in [BitConverter]::GetBytes([uint32]$fileCrc)) { $apply.Add($b) }
foreach ($b in $nameBytes) { $apply.Add($b) }
Add-Plan 0x0417 $apply.ToArray() 'APPLY'

$totalFrames = 0
$seq = $SeqStart
foreach ($item in $plan) { $item | Add-Member -NotePropertyName Seq -NotePropertyValue ([int]($seq -band 0xFF)); $seq++; $fr = Get-Frames (Get-PacketBytes $item.Cmd $item.Seq $item.Payload) $FrameSize; $item | Add-Member -NotePropertyName Frames -NotePropertyValue $fr; $totalFrames += $fr.Count }
Write-Host ("plan: packets={0} frames={1}" -f $plan.Count, $totalFrames)
foreach ($item in $plan | Where-Object { $_.Cmd -notin 0x0302, 0x0303 } | Select-Object -First 8) {
    Write-Host ("  {0} cmd=0x{1:x4} payload={2} frames={3}" -f $item.Label, $item.Cmd, $item.Payload.Length, $item.Frames.Count)
}
if (-not $Send) { Write-Host 'DRY RUN — nothing sent. Add -Send to transmit.'; exit 0 }

# ---------- connect ----------
$addr = [InTheHand.Net.BluetoothAddress]::Parse($Mac)
$uuid = [Guid]$ServiceUuid
$cli = New-Object InTheHand.Net.Sockets.BluetoothClient
$cli.Connect($addr, $uuid)
Write-Host "connected=$($cli.Connected)"
$stream = $cli.GetStream()
$stream.ReadTimeout = 300; $stream.WriteTimeout = 5000
$rx = New-Object System.Collections.Generic.List[byte]

function Send-Packet([int]$cmd, [int]$seq, [byte[]]$payload) {
    $frames = Get-Frames (Get-PacketBytes $cmd $seq $payload) $FrameSize
    foreach ($f in $frames) { $stream.Write($f, 0, $f.Length) }
    $stream.Flush()
    Write-Host ("TX cmd=0x{0:x4} seq=0x{1:x2} plen={2} frames={3}" -f $cmd, $seq, $payload.Length, $frames.Count)
}
function Pump([int]$waitMs, [int]$expectCmd, [int]$expectSeq) {
    $deadline = (Get-Date).AddMilliseconds($waitMs)
    $buf = [byte[]]::new(2048)
    $found = $false
    while ((Get-Date) -lt $deadline -and -not $found) {
        try { $n = $stream.Read($buf, 0, $buf.Length) } catch { $n = 0 }
        if ($n -gt 0) { for ($i = 0; $i -lt $n; $i++) { $rx.Add($buf[$i]) } }
        while ($rx.Count -ge 3 -and $rx[0] -ne 0xAA) { $rx.RemoveAt(0) }
        while ($rx.Count -ge 2 -and $rx[0] -eq 0xAA) {
            $len = 0; $shift = 0; $j = 1
            while ($j -lt $rx.Count) {
                $b = $rx[$j]; $len = $len -bor (($b -band 0x7F) -shl $shift); $shift += 7; $j++
                if (($b -band 0x80) -eq 0) { break }
            }
            if (($rx[$j - 1] -band 0x80) -ne 0) { break }
            $total = $j + $len
            if ($rx.Count -lt $total) { break }
            $frame = $rx.GetRange(0, $total).ToArray(); $rx.RemoveRange(0, $total)
            $slice = $frame[$j]; $control = $slice -band 3
            if ($slice -ne 0) { Write-Host ("RX frag slice=0x{0:x2}" -f $slice); continue }
            if ($frame.Length -lt 9) { continue }
            $cmd = [int]$frame[$j + 2] -bor ([int]$frame[$j + 3] -shl 8)
            $rseq = [int]$frame[$j + 4]
            $plen = [int]$frame[$j + 5] -bor ([int]$frame[$j + 6] -shl 8)
            $pl = @(); if ($plen -gt 0 -and ($j + 7 + $plen) -le $frame.Length) { $pl = $frame[($j + 7)..($j + 6 + $plen)] }
            $hex = if ($pl.Length) { ($pl | ForEach-Object { $_.ToString('x2') }) -join ' ' } else { '' }
            Write-Host ("RX cmd=0x{0:x4} seq=0x{1:x2} plen={2} payload={3}" -f $cmd, $rseq, $plen, $hex)
            if ($cmd -ge 0x0500 -and $cmd -lt 0x0600) {
                if ($cmd -eq 0x0500) { $t = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); Send-Packet ($cmd -bor 0x8000) $rseq ([byte[]](@(0x00) + [BitConverter]::GetBytes([uint32]$t))) }
                else { Send-Packet ($cmd -bor 0x8000) $rseq ([byte[]]@(0x00)) }
            }
            if ($cmd -eq $expectCmd -and $rseq -eq $expectSeq) {
                if ($pl.Length -eq 0 -or $pl[0] -ne 0) { throw ("device refused cmd=0x{0:x4} status=0x{1:x2}" -f ($expectCmd -band 0x7FFF), $(if ($pl.Length) { $pl[0] } else { 0 })) }
                $found = $true
            }
        }
    }
    return $found
}

Pump 600 0 0 | Out-Null
foreach ($item in $plan) {
    Send-Packet $item.Cmd $item.Seq $item.Payload
    $wait = if ($item.Cmd -eq 0x0302) { 2000 } else { 8000 }
    $ok = Pump $wait ($item.Cmd -bor 0x8000) $item.Seq
    if (-not $ok) { Write-Host ("TIMEOUT waiting for cmd=0x{0:x4} seq=0x{1:x2}; aborting" -f ($item.Cmd -bor 0x8000), $item.Seq); Send-Packet 0x0307 0x00 ([byte[]]@()); break }
}
$stream.Close(); $cli.Close()
Write-Host 'done'
