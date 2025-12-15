param(
    [string]$InputDir,
    [ValidateSet(1, 2, 3, 4, 5)]
    [int]$QualityChoice,
    [string]$FfmpegExe,
    [int]$Fps = 10,
    [string]$ImgFormat = "jpg",
    [string]$CustomResolution,
    [int]$CustomCrf,
    [switch]$NoPause
)

function Pause-IfNeeded {
    if (-not $NoPause) { [void](Read-Host "Press Enter to exit") }
}

Write-Host "NOTE: Run via run_mmpeg.cmd or via: powershell.exe -File mmpeg.ps1" -ForegroundColor Yellow
Write-Host "===== H.265 Turntable Encoder =====" -ForegroundColor Cyan
Write-Host "Naming: v{v}h{h}.jpg or v{v}h{h}_{frame}.jpg (numeric sort)" -ForegroundColor DarkCyan

if (-not $InputDir) { $InputDir = Read-Host "Input image folder (e.g. E:\\clientdata\\shitou\\level2)" }
if ([string]::IsNullOrWhiteSpace($InputDir) -or -not (Test-Path -LiteralPath $InputDir)) {
    Write-Error "Input folder not found: $InputDir"
    Pause-IfNeeded
    exit 1
}
$InputDir = (Resolve-Path -LiteralPath $InputDir).Path
$workDir = $InputDir
$listPath = Join-Path $workDir "list.txt"

if (-not $QualityChoice) {
    Write-Host "Quality: 1=1080p 2=720p 3=480p 4=Custom 5=SourceSize" -ForegroundColor Cyan
    $QualityChoice = [int](Read-Host "Choose quality (1/2/3/4/5)")
}

# Locate ffmpeg.exe
$ffmpegExe = $null
if ($FfmpegExe -and (Test-Path -LiteralPath $FfmpegExe)) { $ffmpegExe = (Resolve-Path -LiteralPath $FfmpegExe).Path }
if (-not $ffmpegExe -and $env:FFMPEG_EXE -and (Test-Path -LiteralPath $env:FFMPEG_EXE)) { $ffmpegExe = (Resolve-Path -LiteralPath $env:FFMPEG_EXE).Path }
if (-not $ffmpegExe -and $env:FFMPEG_HOME) {
    $p = Join-Path $env:FFMPEG_HOME "bin\\ffmpeg.exe"
    if (Test-Path -LiteralPath $p) { $ffmpegExe = (Resolve-Path -LiteralPath $p).Path }
}
if (-not $ffmpegExe) {
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) { $ffmpegExe = $cmd.Source }
}
if (-not $ffmpegExe) {
    $candidates = @(
        (Join-Path (Get-Location) "ffmpeg\\bin\\ffmpeg.exe"),
        (Join-Path (Get-Location) "bin\\ffmpeg.exe"),
        "C:\\FFMPEG\\bin\\ffmpeg.exe",
        "C:\\ffmpeg\\bin\\ffmpeg.exe",
        "D:\\FFMPEG\\bin\\ffmpeg.exe",
        "D:\\ffmpeg\\bin\\ffmpeg.exe"
    )
    foreach ($p in $candidates) { if (Test-Path -LiteralPath $p) { $ffmpegExe = $p; break } }
}
if (-not $ffmpegExe) {
    Write-Error "ffmpeg.exe not found. Add C:\\FFMPEG\\bin to PATH or pass -FfmpegExe C:\\FFMPEG\\bin\\ffmpeg.exe"
    Pause-IfNeeded
    exit 1
}
Write-Host ("FFmpeg: " + $ffmpegExe) -ForegroundColor Green

# Quality presets
$preset = "fast"
$resolution = $null
$crf = $null
$outputName = $null

switch ($QualityChoice) {
    1 { $resolution = "1920x1080"; $crf = 28; $outputName = "output_h265_anim_72x37_hd.mp4" }
    2 { $resolution = "1280x720";  $crf = 29; $outputName = "output_h265_anim_72x37_sd.mp4" }
    3 { $resolution = "854x480";   $crf = 30; $outputName = "output_h265_anim_72x37_fluent.mp4" }
    4 {
        $resolution = $(if ($CustomResolution) { $CustomResolution } else { Read-Host "Custom resolution (e.g. 1920x1080)" })
        $crf = $(if ($CustomCrf) { $CustomCrf } else { [int](Read-Host "Custom CRF (20-35, lower=better)" ) })
        $outputName = "output_h265_anim_72x37_custom.mp4"
    }
    5 { $resolution = "source"; $crf = 28; $outputName = "output_h265_anim_source.mp4" }
    default {
        Write-Error ("Invalid quality: " + $QualityChoice)
        Pause-IfNeeded
        exit 1
    }
}
$outputPath = Join-Path $workDir $outputName

# Pick HEVC encoders (this ffmpeg build may not include libx265).
# We'll try them in order during the actual encode, so GPU-only encoders can fail over to software.
function Get-HevcEncoderCandidates {
    param([string]$FfmpegExePath)
    $preferred = @("libx265", "hevc_nvenc", "hevc_amf", "hevc_qsv", "hevc_mf", "libkvazaar")
    $encodersText = & $FfmpegExePath -hide_banner -encoders 2>$null
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($enc in $preferred) {
        if ($encodersText -match ("\s" + [regex]::Escape($enc) + "\s")) {
            [void]$candidates.Add($enc)
        }
    }
    return $candidates.ToArray()
}

function Get-HevcEncoderArgs {
    param([string]$Enc, [int]$Qp, [string]$Preset)
    switch ($Enc) {
        "libx265"     { return @("-crf", "$Qp", "-preset", "$Preset") }
        "hevc_nvenc"  { return @("-rc", "constqp", "-qp", "$Qp", "-preset", "p4") }
        "hevc_amf"    { return @("-rc", "cqp", "-qp_i", "$Qp", "-qp_p", "$Qp") }
        "hevc_qsv"    { return @("-global_quality", "$Qp") }
        "hevc_mf"     { return @("-b:v", "6M") }
        "libkvazaar"  { return @("-kvazaar-params", ("qp=" + $Qp)) }
        default       { return @() }
    }
}

$hevcEncoders = Get-HevcEncoderCandidates -FfmpegExePath $ffmpegExe
if (-not $hevcEncoders -or $hevcEncoders.Count -eq 0) {
    Write-Error "No HEVC encoder found in this ffmpeg build (no libx265 / NVENC / AMF / MF / kvazaar)."
    Pause-IfNeeded
    exit 1
}

# Read images
$imgFormat = $ImgFormat
$allImgs = Get-ChildItem -LiteralPath $InputDir -Filter ("*." + $imgFormat) -File
if (-not $allImgs -or $allImgs.Count -eq 0) {
    Write-Error ("No images found: " + (Join-Path $InputDir ("*." + $imgFormat)))
    Pause-IfNeeded
    exit 1
}

# If requested, use the first image size as output resolution (e.g., 1364x1364)
if ($resolution -eq "source") {
    $firstImg = $allImgs | Select-Object -First 1
    $resolved = $null

    # Try ffprobe in the same folder as ffmpeg
    $ffprobeExe = Join-Path (Split-Path $ffmpegExe -Parent) "ffprobe.exe"
    if (Test-Path -LiteralPath $ffprobeExe) {
        try {
            $probe = & $ffprobeExe -v error -select_streams v:0 -show_entries stream=width,height -of csv=s=x:p=0 $firstImg.FullName 2>$null
            if ($probe -and ($probe -match '^\d+x\d+$')) { $resolved = $probe.Trim() }
        } catch { }
    }

    # Fallback: System.Drawing (works on most Windows desktops)
    if (-not $resolved) {
        try {
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
            $imgObj = [System.Drawing.Image]::FromFile($firstImg.FullName)
            $resolved = ($imgObj.Width.ToString() + "x" + $imgObj.Height.ToString())
            $imgObj.Dispose()
        } catch { }
    }

    if (-not $resolved) {
        Write-Error "Failed to detect source image size for -QualityChoice 5. Please use -QualityChoice 4 with -CustomResolution, or ensure ffprobe.exe exists."
        Pause-IfNeeded
        exit 1
    }

    $resolution = $resolved
    Write-Host ("Source resolution detected: " + $resolution) -ForegroundColor Green
}

# Build list.txt
$angleRegex = '^v(?<v>\d+)h(?<h>\d+)(?:_(?<f>\d+))?\.'
$angleImgs = $allImgs | Where-Object { $_.Name -match $angleRegex }
$useAngleNaming = ($angleImgs.Count -gt 0)

if (Test-Path -LiteralPath $listPath) { Remove-Item -LiteralPath $listPath -Force }
$listLines = New-Object System.Collections.Generic.List[string]

$cols = 72
$rows = 37
$animFrames = 20

if (-not $useAngleNaming) {
    # Legacy mode: infer frames per view if possible; fallback to defaults
    $views = $cols * $rows
    if (($allImgs.Count % $views) -eq 0) {
        $animFrames = [int]($allImgs.Count / $views)
    }
    $totalNeed = $cols * $rows * $animFrames
    $imgList = $allImgs | Sort-Object Name
    if ($imgList.Count -ne $totalNeed) {
        Write-Error ("Image count mismatch. Need " + $totalNeed + " (72x37x" + $animFrames + "), got " + $imgList.Count)
        Pause-IfNeeded
        exit 1
    }
    Write-Host ("Generating list.txt (legacy mode, " + $animFrames + " frames/view, total " + $totalNeed + " frames)...") -ForegroundColor Cyan
    $viewIndex = 0
    for ($r = 0; $r -lt $rows; $r++) {
        for ($c = 0; $c -lt $cols; $c++) {
            $startIdx = $viewIndex * $animFrames
            $endIdx = $startIdx + $animFrames - 1
            for ($i = $startIdx; $i -le $endIdx; $i++) {
                $imgPath = $imgList[$i].FullName.Replace("\\", "/")
                [void]$listLines.Add(("file '" + $imgPath + "'"))
            }
            $viewIndex++
        }
    }
} else {
    # Angle mode: numeric sort by v/h; within view by frame index
    $parsed = foreach ($img in $angleImgs) {
        if ($img.Name -match $angleRegex) {
            [PSCustomObject]@{
                File = $img
                V    = [int]$Matches['v']
                H    = [int]$Matches['h']
                F    = $(if ($Matches.ContainsKey('f') -and $Matches['f']) { [int]$Matches['f'] } else { 0 })
            }
        }
    }
    $uniqueV = $parsed | Select-Object -ExpandProperty V -Unique | Sort-Object
    $uniqueH = $parsed | Select-Object -ExpandProperty H -Unique | Sort-Object
    $rows = $uniqueV.Count
    $cols = $uniqueH.Count

    $grouped = $parsed | Group-Object V, H
    $counts = $grouped | Select-Object -ExpandProperty Count -Unique | Sort-Object
    if ($counts.Count -ne 1) {
        Write-Error ("Per-view frame count mismatch: " + ($counts -join ","))
        Pause-IfNeeded
        exit 1
    }
    $animFrames = [int]$counts[0]
    $totalNeed = $rows * $cols * $animFrames
    if ($parsed.Count -ne $totalNeed) {
        Write-Error ("Missing views. Need " + $totalNeed + " (" + $rows + "x" + $cols + "x" + $animFrames + "), got " + $parsed.Count)
        Pause-IfNeeded
        exit 1
    }

    Write-Host ("Generating list.txt (angle mode: " + $rows + "x" + $cols + ", " + $animFrames + " frames/view, total " + $totalNeed + ")...") -ForegroundColor Cyan
    foreach ($v in $uniqueV) {
        foreach ($h in $uniqueH) {
            $frames = $parsed | Where-Object { $_.V -eq $v -and $_.H -eq $h } | Sort-Object F, @{Expression = { $_.File.Name }; Ascending = $true }
            foreach ($fr in $frames) {
                $imgPath = $fr.File.FullName.Replace("\\", "/")
                [void]$listLines.Add(("file '" + $imgPath + "'"))
            }
        }
    }
}

# Write list.txt as UTF-8 (no BOM) for ffmpeg concat demuxer compatibility
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# IMPORTANT: concat demuxer needs timestamps. Without explicit durations, ffmpeg may assume 25fps
# and then drop frames when encoding to -r $Fps. Add "duration" lines so every image becomes 1 frame at $Fps.
$dur = [double](1.0 / $Fps)
$durStr = $dur.ToString("0.############", [System.Globalization.CultureInfo]::InvariantCulture)

$concatLines = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $listLines.Count; $i++) {
    [void]$concatLines.Add($listLines[$i])
    if ($i -lt ($listLines.Count - 1)) {
        [void]$concatLines.Add(("duration " + $durStr))
    }
}
# Repeat last file (ffmpeg concat demuxer requirement when using duration directives)
if ($listLines.Count -gt 0) {
    [void]$concatLines.Add($listLines[$listLines.Count - 1])
}

[System.IO.File]::WriteAllLines($listPath, $concatLines.ToArray(), $utf8NoBom)

# Video filter: scale with padding (avoid stretching square images into 16:9)
$wh = $resolution -split "x"
if ($wh.Count -ne 2 -or -not ($wh[0] -as [int]) -or -not ($wh[1] -as [int])) {
    Write-Error ("Bad resolution: " + $resolution + " (expected like 1920x1080)")
    Pause-IfNeeded
    exit 1
}
$outW = [int]$wh[0]
$outH = [int]$wh[1]
$vf = ("scale=w=" + $outW + ":h=" + $outH + ":force_original_aspect_ratio=decrease," +
       "pad=w=" + $outW + ":h=" + $outH + ":(ow-iw)/2:(oh-ih)/2,setsar=1")

Write-Host ("Encoding: " + $outputPath) -ForegroundColor Cyan
$encodeOk = $false
foreach ($enc in $hevcEncoders) {
    $encArgs = Get-HevcEncoderArgs -Enc $enc -Qp $crf -Preset $preset
    Write-Host ("Trying encoder: " + $enc) -ForegroundColor DarkCyan

    if (Test-Path -LiteralPath $outputPath) { Remove-Item -LiteralPath $outputPath -Force }

    & $ffmpegExe -y `
        -f concat -safe 0 -i $listPath `
        -c:v $enc @encArgs `
        -pix_fmt yuv420p -r $Fps -vf $vf `
        -threads 4 -avoid_negative_ts make_zero `
        $outputPath

    if (($LASTEXITCODE -eq 0) -and (Test-Path -LiteralPath $outputPath)) {
        $encodeOk = $true
        break
    }
}

if ($encodeOk -and (Test-Path -LiteralPath $outputPath)) {
    $fileSize = (Get-Item -LiteralPath $outputPath).Length / 1MB
    Write-Host ("Done: " + $outputPath + " (" + $fileSize.ToString("0.0") + " MB)") -ForegroundColor Green
    Write-Host ("Params: " + $cols + "x" + $rows + ", " + $animFrames + " frames/view, " + $resolution + ", CRF=" + $crf + ", FPS=" + $Fps) -ForegroundColor DarkGreen
} else {
    Write-Error "Encoding failed: output file not created (no encoder succeeded)."
}

Pause-IfNeeded