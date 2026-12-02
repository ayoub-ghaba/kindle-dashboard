<#
    Build-KindleDashboard.ps1
    Renders ONE 600x800 e-ink dashboard image for a jailbroken Kindle 4 (D01100).
    - White background, black text (reflective e-ink reads best this way).
    - Everything stays above y=490: the bottom third of this Kindle's screen is cracked.
    - Big clock, date, Kindle battery (passed in by the Kindle), city + last data update.
    - Weather (Open-Meteo) and prayer times (Aladhan) are cached for $DataMaxAgeMin minutes,
      so the image can be re-rendered every minute for the clock without hammering the APIs.
    - Reuses events.json / quotes.json from the PhotoFrameWidgets folder.
    Output: true 8-bit grayscale PNG (what the Kindle's eips expects).
#>
[CmdletBinding()]
param(
    [string]$Out = "$PSScriptRoot\kindle.png",
    [string]$City = "Demnate",
    [double]$Lat = 31.73443,
    [double]$Lon = -7.00505,
    [string]$ConfigDir = "C:\Users\A D M I N\Documents\PhotoFrameWidgets",
    [int]$Battery = -1,
    [int]$Charging = 0,
    [int]$Wifi = -1,
    [switch]$Cloud,
    [string]$TimeZone = 'Morocco Standard Time',
    [int]$DataMaxAgeMin = 30,
    [int]$W = 600,
    [int]$H = 800
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
$CI = [System.Globalization.CultureInfo]::InvariantCulture

# True 8-bit grayscale PNG writer (PNG colour type 0).
if (-not ('GrayPng' -as [type])) {
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.IO;
using System.IO.Compression;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class GrayPng {
    static uint[] table;
    static uint Crc(byte[] buf, int off, int len, uint c) {
        if (table == null) {
            table = new uint[256];
            for (uint n = 0; n < 256; n++) { uint k = n; for (int j = 0; j < 8; j++) k = (k & 1) != 0 ? 0xEDB88320u ^ (k >> 1) : k >> 1; table[n] = k; }
        }
        for (int i = off; i < off + len; i++) c = table[(c ^ buf[i]) & 0xFF] ^ (c >> 8);
        return c;
    }
    static void BE(Stream s, uint v) { s.WriteByte((byte)(v >> 24)); s.WriteByte((byte)(v >> 16)); s.WriteByte((byte)(v >> 8)); s.WriteByte((byte)v); }
    static void Chunk(Stream s, string type, byte[] data) {
        byte[] t = System.Text.Encoding.ASCII.GetBytes(type);
        BE(s, (uint)data.Length); s.Write(t, 0, 4); s.Write(data, 0, data.Length);
        uint c = Crc(t, 0, 4, 0xFFFFFFFFu); c = Crc(data, 0, data.Length, c); BE(s, c ^ 0xFFFFFFFFu);
    }
    public static void Save(Bitmap bmp, string path) {
        int w = bmp.Width, h = bmp.Height;
        BitmapData bd = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        int stride = bd.Stride; byte[] src = new byte[stride * h];
        Marshal.Copy(bd.Scan0, src, 0, src.Length); bmp.UnlockBits(bd);
        byte[] raw = new byte[(w + 1) * h];
        for (int y = 0; y < h; y++) {
            raw[y * (w + 1)] = 0;
            for (int x = 0; x < w; x++) {
                int i = y * stride + x * 4;
                raw[y * (w + 1) + 1 + x] = (byte)((src[i + 2] * 299 + src[i + 1] * 587 + src[i] * 114) / 1000);
            }
        }
        uint a = 1, b = 0;
        foreach (byte v in raw) { a = (a + v) % 65521; b = (b + a) % 65521; }
        byte[] z;
        using (MemoryStream ms = new MemoryStream()) {
            ms.WriteByte(0x78); ms.WriteByte(0x9C);
            using (DeflateStream ds = new DeflateStream(ms, CompressionMode.Compress, true)) ds.Write(raw, 0, raw.Length);
            BE(ms, (b << 16) | a);
            z = ms.ToArray();
        }
        using (FileStream fs = new FileStream(path, FileMode.Create)) {
            fs.Write(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }, 0, 8);
            using (MemoryStream ih = new MemoryStream()) { BE(ih, (uint)w); BE(ih, (uint)h); ih.WriteByte(8); ih.WriteByte(0); ih.WriteByte(0); ih.WriteByte(0); ih.WriteByte(0); Chunk(fs, "IHDR", ih.ToArray()); }
            Chunk(fs, "IDAT", z);
            Chunk(fs, "IEND", new byte[0]);
        }
    }
}
'@
}

# ---- colors (grayscale) ----
function GRAY([int]$v){ [System.Drawing.Color]::FromArgb(255,$v,$v,$v) }
$BLACK = GRAY 0; $DARK = GRAY 55; $MID = GRAY 110; $LIGHT = GRAY 180; $WHITE = GRAY 255

# ---- text helpers ----
function Resolve-Style($s){ switch($s){ 'Bold'{'Bold'} 'Italic'{'Italic'} default{'Regular'} } }
function NewFont($size,$style){ New-Object System.Drawing.Font('Segoe UI',[single]$size,[System.Drawing.FontStyle]::(Resolve-Style $style),[System.Drawing.GraphicsUnit]::Pixel) }
function T($g,$text,$size,$style,$brush,$x,$y,$align='Near'){
    $f=NewFont $size $style
    $sf=New-Object System.Drawing.StringFormat; $sf.Alignment=[System.Drawing.StringAlignment]::$align
    $g.DrawString($text,$f,$brush,[single]$x,[single]$y,$sf); $f.Dispose(); $sf.Dispose()
}
function TBox($g,$text,$size,$style,$brush,$x,$y,$w,$h){
    $f=NewFont $size $style
    $sf=New-Object System.Drawing.StringFormat; $sf.Alignment='Center'; $sf.LineAlignment='Center'
    $r=New-Object System.Drawing.RectangleF([single]$x,[single]$y,[single]$w,[single]$h)
    $g.DrawString($text,$f,$brush,$r,$sf); $f.Dispose(); $sf.Dispose()
}
function HLine($g,$y){ $p=New-Object System.Drawing.Pen($LIGHT,2); $g.DrawLine($p,$M,$y,($W-$M),$y); $p.Dispose() }

# ---- WMO weather code -> label + simple category ----
function WxInfo([int]$c){
    switch -regex ([string]$c){
        '^0$' {@{l='Clear';cat='clear'}} '^1$' {@{l='Mainly clear';cat='clear'}}
        '^2$' {@{l='Partly cloudy';cat='partly'}} '^3$' {@{l='Overcast';cat='cloud'}}
        '^(45|48)$' {@{l='Fog';cat='fog'}} '^(51|53|55|56|57)$' {@{l='Drizzle';cat='rain'}}
        '^(61|63|65|66|67|80|81|82)$' {@{l='Rain';cat='rain'}} '^(71|73|75|77|85|86)$' {@{l='Snow';cat='snow'}}
        '^(95|96|99)$' {@{l='Thunderstorm';cat='storm'}} default {@{l="Code $c";cat='cloud'}}
    }
}
function DrawIcon($g,$cat,$cx,$cy,$s){
    $pen=New-Object System.Drawing.Pen($BLACK,[single]($s*0.08)); $pen.StartCap='Round'; $pen.EndCap='Round'
    $bk=New-Object System.Drawing.SolidBrush($BLACK)
    switch($cat){
        'clear' { for($a=0;$a -lt 360;$a+=45){$r=[Math]::PI*$a/180; $g.DrawLine($pen,[single]($cx+[Math]::Cos($r)*$s*0.7),[single]($cy+[Math]::Sin($r)*$s*0.7),[single]($cx+[Math]::Cos($r)*$s*1.0),[single]($cy+[Math]::Sin($r)*$s*1.0))}
                  $g.DrawEllipse((New-Object System.Drawing.Pen($BLACK,[single]($s*0.1))),[single]($cx-$s*0.5),[single]($cy-$s*0.5),[single]$s,[single]$s) }
        default {
            $g.FillEllipse($bk,[single]($cx-$s*0.9),[single]($cy-$s*0.1),[single]($s*0.8),[single]($s*0.8))
            $g.FillEllipse($bk,[single]($cx-$s*0.35),[single]($cy-$s*0.5),[single]($s*0.9),[single]($s*0.9))
            $g.FillEllipse($bk,[single]($cx+$s*0.25),[single]($cy-$s*0.15),[single]($s*0.75),[single]($s*0.75))
            $g.FillRectangle($bk,[single]($cx-$s*0.7),[single]($cy+$s*0.25),[single]($s*1.55),[single]($s*0.4))
            $wb=New-Object System.Drawing.SolidBrush($WHITE)
            $g.FillEllipse($wb,[single]($cx-$s*0.72),[single]($cy+0.02*$s),[single]($s*0.62),[single]($s*0.55))
            $g.FillEllipse($wb,[single]($cx-$s*0.25),[single]($cy-$s*0.32),[single]($s*0.7),[single]($s*0.7))
            $g.FillEllipse($wb,[single]($cx+$s*0.32),[single]($cy+0.0*$s),[single]($s*0.55),[single]($s*0.55))
            $g.FillRectangle($wb,[single]($cx-$s*0.55),[single]($cy+$s*0.28),[single]($s*1.25),[single]($s*0.3))
            $wb.Dispose()
            if($cat -eq 'rain'){ for($i=-1;$i -le 1;$i++){$x=$cx+$i*$s*0.4; $g.DrawLine($pen,[single]$x,[single]($cy+$s*0.5),[single]($x-$s*0.12),[single]($cy+$s*0.8))} }
        }
    }
    $pen.Dispose(); $bk.Dispose()
}

# ---- battery icon: outline, fill to level, terminal nub, bolt when charging ----
function DrawBattery($g,$x,$y,$level,$charging){
    $pen=New-Object System.Drawing.Pen($BLACK,2); $bk=New-Object System.Drawing.SolidBrush($BLACK)
    $g.DrawRectangle($pen,$x,$y,44,22)
    $g.FillRectangle($bk,($x+44),($y+7),5,8)
    if($level -ge 0){
        $fw=[int][Math]::Round(40*[Math]::Min(100,$level)/100)
        if($fw -gt 0){ $g.FillRectangle($bk,($x+2),($y+2),$fw,19) }
    }
    if($charging -eq 1){
        $bx=$x-20; $pts=@(
            (New-Object System.Drawing.PointF([single]($bx+9),[single]$y)),
            (New-Object System.Drawing.PointF([single]($bx+1),[single]($y+13))),
            (New-Object System.Drawing.PointF([single]($bx+7),[single]($y+13))),
            (New-Object System.Drawing.PointF([single]($bx+5),[single]($y+23))),
            (New-Object System.Drawing.PointF([single]($bx+14),[single]($y+9))),
            (New-Object System.Drawing.PointF([single]($bx+8),[single]($y+9))))
        $g.FillPolygon($bk,$pts)
    }
    $pen.Dispose(); $bk.Dispose()
}

# ---- Wi-Fi icon: three arcs + dot; weak bars drawn hollow ----
function DrawWifi($g,$cx,$cy,$level){
    $bk=New-Object System.Drawing.SolidBrush($BLACK)
    $full=New-Object System.Drawing.Pen($BLACK,3)
    $faint=New-Object System.Drawing.Pen($LIGHT,3)
    # how many of the three arcs are "lit" (level is 0-100; -1 = unknown but connected)
    $bars = if ($level -lt 0) { 3 } elseif ($level -ge 66) { 3 } elseif ($level -ge 33) { 2 } elseif ($level -gt 0) { 1 } else { 0 }
    $i=1
    foreach($r in @(7,13,19)){
        $p = if ($i -le $bars) { $full } else { $faint }
        $g.DrawArc($p, [single]($cx-$r), [single]($cy-$r), [single]($r*2), [single]($r*2), -135, 90)
        $i++
    }
    $g.FillEllipse($bk,[single]($cx-2.5),[single]($cy-2.5),[single]5,[single]5)
    $bk.Dispose(); $full.Dispose(); $faint.Dispose()
}

function LoadJsonArray($path){
    if(Test-Path $path){ try{ $raw=Get-Content $path -Raw -Encoding UTF8; $p=ConvertFrom-Json $raw; return @($p) }catch{ return @() } }
    return @()
}

# ---- data: weather + prayer, cached for $DataMaxAgeMin minutes ----
$cacheFile = Join-Path $PSScriptRoot "data-cache.json"
$cached = $null
if (Test-Path $cacheFile) { try { $cached = Get-Content $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $cached = $null } }
$cacheTime = if ($cached) { [datetime]::ParseExact($cached.fetched,'yyyy-MM-ddTHH:mm:ss',$CI) } else { [datetime]::MinValue }

# One flaky call should not blank out a whole section, so retry a few times with a
# pause. (A single failed weather call is what produced "Weather unavailable".)
function Get-Json($uri, $tries = 4) {
    for ($i = 1; $i -le $tries; $i++) {
        try {
            return Invoke-RestMethod -TimeoutSec 25 -Uri $uri -Headers @{ 'User-Agent' = 'kindle-dashboard' }
        } catch {
            Write-Host ("attempt {0}/{1} failed: {2}" -f $i, $tries, $_.Exception.Message)
            if ($i -lt $tries) { Start-Sleep -Seconds (3 * $i) }
        }
    }
    return $null
}

$wx=$null; $pr=$null; $fetched=$null
if ($cached -and ((Get-Date) - $cacheTime).TotalMinutes -lt $DataMaxAgeMin) {
    $wx=$cached.wx; $pr=$cached.pr; $fetched=$cacheTime
} else {
    $lat=$Lat.ToString($CI); $lon=$Lon.ToString($CI)
    $wx = Get-Json "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m&daily=weather_code,temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=4"
    $pr = Get-Json "https://api.aladhan.com/v1/timings?latitude=$lat&longitude=$lon&method=21"
    if (-not $wx) { Write-Host "WARNING: weather could not be fetched" }
    if (-not $pr) { Write-Host "WARNING: prayer times could not be fetched" }
    if ($wx -and $pr) {
        $fetched = Get-Date
        @{ fetched = $fetched.ToString('yyyy-MM-ddTHH:mm:ss',$CI); wx = $wx; pr = $pr } | ConvertTo-Json -Depth 20 | Set-Content $cacheFile -Encoding UTF8
    } elseif ($cached) {
        # API down: keep showing the last good data
        if (-not $wx) { $wx = $cached.wx }; if (-not $pr) { $pr = $cached.pr }; $fetched = $cacheTime
    } elseif ($wx -or $pr) { $fetched = Get-Date }
}

# ---- canvas ----
$bmp=New-Object System.Drawing.Bitmap($W,$H)
$g=[System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode='AntiAlias'; $g.TextRenderingHint='ClearTypeGridFit'
$g.Clear($WHITE)
$blk=New-Object System.Drawing.SolidBrush($BLACK)
$dk =New-Object System.Drawing.SolidBrush($DARK)
$md =New-Object System.Drawing.SolidBrush($MID)
# In cloud mode the build machine runs on UTC, so convert to the display time zone.
if ($Cloud) {
    try { $now = [System.TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([datetime]::UtcNow, $TimeZone) }
    catch { $now = [datetime]::UtcNow.AddHours(1) }   # Morocco is UTC+1
    if ($fetched) { try { $fetched = [System.TimeZoneInfo]::ConvertTimeBySystemTimeZoneId($fetched.ToUniversalTime(), $TimeZone) } catch { } }
} else { $now = Get-Date }
$M=28

# ---- header -----------------------------------------------------------------
# LEFT  (x 0-330, y 0-130) is RESERVED: in cloud mode the Kindle stamps the live
#       clock and a battery/Wi-Fi line there itself, every minute.
# RIGHT carries the big bold weekday, the date, the place and the data time.
# A heavy black rule closes the header - reads crisply on e-ink.
if (-not $Cloud) {
    # Local mode draws what the Kindle would otherwise stamp.
    T $g $now.ToString('HH:mm',$CI) 58 'Bold' $blk 20 0
    $st = "WiFi {0}%  Bat {1}%" -f $(if($Wifi -ge 0){$Wifi}else{'--'}), $(if($Battery -ge 0){$Battery}else{'--'})
    if ($Charging -eq 1) { $st += "  +" }
    T $g $st 19 'Bold' $dk 24 86
}
T $g $now.ToString('dddd',$CI).ToUpper() 36 'Bold' $blk ($W-$M) 14 'Far'
T $g $now.ToString('d MMMM yyyy',$CI) 20 'Regular' $dk ($W-$M) 62 'Far'
T $g ("{0}, Morocco" -f $City) 17 'Regular' $dk ($W-$M) 88 'Far'
$dataText = if ($fetched) { "Data " + $fetched.ToString('HH:mm',$CI) } else { "No data" }
if (-not $Cloud -and $fetched -and ((Get-Date) - $fetched).TotalMinutes -gt 70) { $dataText += " (old)" }
T $g $dataText 15 'Regular' $md ($W-$M) 110 'Far'
$rule = New-Object System.Drawing.SolidBrush($BLACK)
$g.FillRectangle($rule, $M, 134, ($W - 2*$M), 4)
$rule.Dispose()

# Weather
if($wx){
    $wi=WxInfo ([int]$wx.current.weather_code)
    DrawIcon $g $wi.cat 78 200 40
    $temp=[Math]::Round([double]$wx.current.temperature_2m)
    T $g ("{0}" -f $temp) 74 'Bold' $blk 140 142
    $tf=NewFont 74 'Bold'; $tw=$g.MeasureString(("{0}" -f $temp),$tf); $tf.Dispose()
    T $g ([char]0x00B0) 38 'Bold' $dk (140+$tw.Width-14) 150
    T $g $wi.l 25 'Bold' $blk 145 224
    $hi=[Math]::Round([double]$wx.daily.temperature_2m_max[0]); $lo=[Math]::Round([double]$wx.daily.temperature_2m_min[0])
    T $g ("Today {0}{2} / {1}{2}" -f $hi,$lo,[char]0x00B0) 20 'Regular' $dk ($W-$M) 172 'Far'
    $feels=[Math]::Round([double]$wx.current.apparent_temperature); $hum=[int]$wx.current.relative_humidity_2m; $wind=[Math]::Round([double]$wx.current.wind_speed_10m)
    T $g ("Feels {0}{3}   Humidity {1}%   Wind {2} km/h" -f $feels,$hum,$wind,[char]0x00B0) 19 'Regular' $dk $M 258
} else { T $g "Weather unavailable" 24 'Regular' $md $M 190 }
HLine $g 292

# Prayer times (5 columns), next one highlighted
if($pr){
    $t=$pr.data.timings; $order=@('Fajr','Dhuhr','Asr','Maghrib','Isha')
    try{ $nowMa=[System.TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([datetime]::UtcNow,'Morocco Standard Time') }catch{ $nowMa=$now }
    $next='Fajr'
    foreach($p in $order){ $hm=([string]$t.$p).Substring(0,5); $pt=[datetime]::ParseExact($hm,'HH:mm',$CI); $pt=$nowMa.Date.AddHours($pt.Hour).AddMinutes($pt.Minute); if($pt -gt $nowMa){$next=$p;break} }
    $colW=($W-2*$M)/5
    for($i=0;$i -lt 5;$i++){
        $p=$order[$i]
        if($p -eq $next){ $g.FillRectangle($blk,[single]($M+$colW*$i+4),[single]302,[single]($colW-8),[single]62); $nb=$WHITE }else{ $nb=$BLACK }
        $nbrush=New-Object System.Drawing.SolidBrush($nb)
        TBox $g $p 18 'Bold' $nbrush ($M+$colW*$i) 306 $colW 24
        TBox $g (([string]$t.$p).Substring(0,5)) 23 'Bold' $nbrush ($M+$colW*$i) 332 $colW 28
        $nbrush.Dispose()
    }
} else { T $g "Prayer times unavailable" 22 'Regular' $md $M 320 }
HLine $g 376

# Countdown (events.json; yearly events roll over)
$events=@(LoadJsonArray "$ConfigDir\events.json")
if($events.Count -eq 0){ $events=@([pscustomobject]@{date='2027-06-01';label='My birthday';yearly=$true}) }
$today=$now.Date; $up=@()
foreach($e in $events){ try{ $d=[datetime]::ParseExact($e.date,'yyyy-MM-dd',$CI) }catch{ continue }
    if($e.yearly){ try{ $d=[datetime]::new($today.Year,$d.Month,$d.Day) }catch{}; if($d -lt $today){ $d=$d.AddYears(1) } }
    $days=[int][math]::Floor((($d-$today).TotalDays)); if($days -ge 0){ $up+=[pscustomobject]@{label=$e.label;days=$days} } }
$up=@($up|Sort-Object days)
if($up.Count){ $ev=$up[0]; $dtxt= if($ev.days -eq 0){'Today!'}elseif($ev.days -eq 1){'1 day'}else{"$($ev.days) days"}
    T $g ("{0}  to  {1}" -f $dtxt,$ev.label) 27 'Bold' $blk $M 384 }

# Quote (quotes.json; one per day)
$quotes=@(LoadJsonArray "$ConfigDir\quotes.json")
if($quotes.Count -eq 0){ $quotes=@('Little by little, the bird builds its nest.') }
$q='"'+$quotes[((Get-Date).DayOfYear % $quotes.Count)]+'"'
TBox $g $q 19 'Italic' $dk $M 420 ($W-2*$M) 66
# nothing below y=490: cracked area

$blk.Dispose();$dk.Dispose();$md.Dispose();$g.Dispose()

# save as true 8-bit grayscale PNG (write to temp, then swap)
$tmpOut = "$Out.tmp"
[GrayPng]::Save($bmp, $tmpOut)
Move-Item -Force $tmpOut $Out
$bmp.Dispose()
