# ---------------------------------------------------------------------------
#  AVR tools + USBasp for WSL - one-command installer for students
#
#  Start page: https://github.com/capnkeith/one-world-montessori/tree/avr-setup
#  (copy the command there, paste into PowerShell, press Enter). Click "Yes" when Windows asks.
#  It installs: WSL + Ubuntu, avr-gcc, avrdude, usbipd-win, and a hidden
#  helper that connects the USBasp to Ubuntu automatically, every time.
#  It also clones github.com/capnkeith/robotics_labs into ~/robotics_labs.
#  Safe to run again: it skips anything that is already done.
#
#  Logs: %TEMP%\avr-setup.log (everything, including the Linux output)
#        %TEMP%\avr-setup-admin.log (the part that needs administrator rights)
#
#  Test-only switches (environment variables): AVR_DISTRO=<name> installs a
#  separate test copy of Ubuntu; AVR_TEST_SKIP_ADMIN=1 skips the admin part;
#  AVR_TEST_NOPAUSE=1 never waits for a key.
# ---------------------------------------------------------------------------
param([string]$Mode = "user", [string]$StatusFile = "", [switch]$Resume)

$ErrorActionPreference = "Continue"   # native tools write warnings to stderr; we check results ourselves
$env:WSL_UTF8 = "1"
$Distro    = if ($env:AVR_DISTRO) { $env:AVR_DISTRO } else { "Ubuntu" }
$Home2     = Join-Path $env:ProgramData "AVR-Setup"
$Helper    = Join-Path $Home2 "usbasp-wsl.ps1"
$SelfCopy  = Join-Path $Home2 "install.ps1"
$TaskName  = "USBasp to WSL"
$ResumeTask = "AVR Setup - continue"
$HwId      = "16c0:05dc"
$Usbipd    = Join-Path $env:ProgramFiles "usbipd-win\usbipd.exe"
$Log       = Join-Path $env:TEMP "avr-setup.log"
$Interactive = -not $env:AVR_TEST_NOPAUSE

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Add-Log([string]$text) { Add-Content -Path $Log -Value $text -Encoding UTF8 }

function Test-WslReady {
    # Through cmd so the "WSL is not installed" message never shows as red text.
    cmd.exe /c "wsl.exe --version >nul 2>&1"
    return ($LASTEXITCODE -eq 0)
}
function Test-PolicyPresent {
    if (-not (Test-Path $Usbipd)) { return $false }
    return [bool](& $Usbipd policy list 2>$null | Select-String -SimpleMatch $HwId)
}
function Test-UsbaspPlugged {
    # While attached to Linux, Windows lists it as "USBIP Shared Device"
    # instead, so also ask usbipd (when it is installed).
    if (Test-Path $Usbipd) {
        if (& $Usbipd list 2>$null | Select-String -SimpleMatch $HwId) { return $true }
    }
    return [bool](Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
                  Where-Object { $_.InstanceId -like "USB\VID_16C0&PID_05DC*" })
}
function Test-KeyPressed([string]$key) {
    try {
        while ([Console]::KeyAvailable) {
            if ([Console]::ReadKey($true).Key.ToString() -eq $key) { return $true }
        }
    } catch {}
    return $false
}
function Wait-Enter([string]$msg) {
    if ($Interactive) { Read-Host $msg | Out-Null }
}

# The hidden helper. It runs at every sign-in and keeps trying to attach the
# USBasp. Attaching only works while Ubuntu is running, so when Ubuntu is
# closed or the USBasp is unplugged it simply waits and tries again.
$HelperText = @'
# Connects a USBasp to WSL whenever it is plugged in and Linux is running.
# Started hidden at every sign-in by the "USBasp to WSL" scheduled task.
$ErrorActionPreference = "SilentlyContinue"
$env:WSL_UTF8 = "1"
$usbipd = Join-Path $env:ProgramFiles "usbipd-win\usbipd.exe"
while ($true) {
    $line = & $usbipd list 2>$null | Select-String -SimpleMatch "16c0:05dc" | Select-Object -First 1
    if ($line -and $line.Line -notmatch "Attached") {
        # Only attach while some Linux is running - never start WSL ourselves.
        $all     = @(& wsl.exe --list --quiet 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $running = & wsl.exe --list --running --quiet 2>$null | Where-Object { $all -contains $_.Trim() }
        if ($running) { & $usbipd attach --wsl --hardware-id 16c0:05dc *> $null }
    }
    Start-Sleep -Seconds 2
}
'@

# ===========================================================================
#  ADMIN PART - runs hidden, with administrator rights, after "Yes".
#  Everything here is for the whole computer, so every pupil who signs in
#  gets the USBasp connected automatically. It reports progress by writing
#  lines to $StatusFile, which the pupil's window shows.
# ===========================================================================
if ($Mode -eq "admin") {
    $adminLog = if ($StatusFile) { Join-Path (Split-Path $StatusFile) "avr-setup-admin.log" } else { Join-Path $env:TEMP "avr-setup-admin.log" }
    Start-Transcript -Path $adminLog -Append | Out-Null
    function Set-Status([string]$text) {
        Write-Host ">> $text"
        if ($StatusFile) { Add-Content -Path $StatusFile -Value $text -Encoding UTF8 }
    }
    $code = 0
    try {
        $reboot = $false
        New-Item -ItemType Directory -Force $Home2 | Out-Null
        Copy-Item -LiteralPath $PSCommandPath -Destination $SelfCopy -Force -ErrorAction SilentlyContinue
        Set-Content -Path $Helper -Value $HelperText -Encoding UTF8

        if (-not (Test-WslReady)) {
            Set-Status "Downloading WSL (Linux for Windows)..."
            & wsl.exe --install --no-distribution --web-download
            $reboot = $true
        }
        foreach ($f in "VirtualMachinePlatform", "Microsoft-Windows-Subsystem-Linux") {
            if ((Get-WindowsOptionalFeature -Online -FeatureName $f).State -ne "Enabled") {
                Set-Status "Turning on Windows feature: $f..."
                Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart | Out-Null
                $reboot = $true
            }
        }

        if (-not (Test-Path $Usbipd)) {
            Set-Status "Downloading usbipd (lets Linux use USB devices)..."
            try {
                & winget install --id dorssel.usbipd-win --exact --silent --scope machine `
                    --accept-package-agreements --accept-source-agreements --disable-interactivity
            } catch {}
            if (-not (Test-Path $Usbipd)) {
                # winget missing or blocked: download the installer from GitHub instead.
                $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
                $rel  = Invoke-RestMethod "https://api.github.com/repos/dorssel/usbipd-win/releases/latest" -UseBasicParsing
                $msi  = $rel.assets | Where-Object { $_.name -like "*$arch.msi" } | Select-Object -First 1
                $dst  = Join-Path $env:TEMP $msi.name
                Invoke-WebRequest $msi.browser_download_url -OutFile $dst -UseBasicParsing
                Start-Process msiexec.exe -ArgumentList "/i `"$dst`" /qn /norestart" -Wait
            }
            if (-not (Test-Path $Usbipd)) { throw "usbipd-win did not install" }
        }

        if (-not (Test-PolicyPresent)) {
            Set-Status "Allowing the USBasp to be shared with Linux..."
            & $Usbipd policy add --effect Allow --operation AutoBind --hardware-id $HwId
        }

        Set-Status "Setting up the automatic USBasp connection..."
        $action    = New-ScheduledTaskAction -Execute "conhost.exe" `
                       -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`""
        $trigger   = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -GroupId "S-1-5-32-545" -RunLevel Limited   # every user
        $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
                       -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
            -Settings $settings -Description "Connects a USBasp programmer to WSL automatically." -Force | Out-Null

        if ($reboot) { $code = 3010 }
    } catch {
        Write-Host "ERROR: $_"
        Set-Status "ERROR: $_"
        $code = 2
    }
    if ($StatusFile) { Add-Content -Path $StatusFile -Value "EXIT $code" -Encoding UTF8 }
    Stop-Transcript | Out-Null
    exit $code
}

# ===========================================================================
#  USER PART - runs as the pupil, in the one window they see.
# ===========================================================================
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
Add-Log "`r`n===== AVR setup started $(Get-Date) (resume=$Resume)"

$Facts = @(
    "The ATmega328P chip is the brain of an Arduino Uno.",
    "An ATmega328P has 32 KB of memory for your program.",
    "At 16 MHz, an AVR chip runs about 16 million instructions every second.",
    "avrdude is the program that sends your code through the USBasp into the chip.",
    "The USBasp is open hardware: anyone may build one. Thomas Fischl designed it.",
    "avr-gcc turns your C code into machine code the chip understands.",
    "A .hex file is your program, written as text the programmer can send.",
    "Atmel created the AVR chip family in 1996.",
    "Many AVR chips run happily on two AA batteries.",
    "WSL runs a real Linux system inside Windows, in a tiny virtual computer.",
    "'Blink' - flashing an LED - is the 'Hello, world!' of microcontrollers.",
    "Your program stays in the chip even when the power is off."
)
$script:FactIndex = Get-Random -Maximum $Facts.Count
$TotalSteps = 5

function Show-Banner {
    if ($Interactive) { Clear-Host }
    Write-Host ""
    Write-Host "  =============================================" -ForegroundColor Green
    Write-Host "     AVR + USBasp setup" -ForegroundColor Green
    Write-Host "  =============================================" -ForegroundColor Green
    Write-Host ""
}
function Show-Step([int]$n, [string]$title) {
    Write-Host ""
    Write-Host "  Step $n of $TotalSteps : $title" -ForegroundColor Cyan
}
function Show-Done([string]$text, [TimeSpan]$took) {
    $t = if ($took.TotalSeconds -ge 1) { "  ({0}:{1:00})" -f [int][Math]::Floor($took.TotalMinutes), $took.Seconds } else { "" }
    Write-Host "     [done] $text$t" -ForegroundColor Green
}
function Show-Skip([string]$text) { Write-Host "     [done] $text (already set up)" -ForegroundColor DarkGreen }

function Fail([string]$msg) {
    Write-Progress -Activity "AVR setup" -Completed
    Add-Log "PROBLEM: $msg"
    Write-Host ""
    Write-Host "  PROBLEM: $msg" -ForegroundColor Red
    Write-Host "  Show this screen to your teacher." -ForegroundColor Yellow
    Write-Host "  (Details are saved in $Log)" -ForegroundColor DarkGray
    Wait-Enter "`n  Press Enter to close"
    exit 1
}

# Draws a progress bar while $IsRunning returns true. $Expected (seconds) only
# sets how fast the bar fills; it stops at 95% until the work really ends.
function Show-ProgressWhile([int]$n, [string]$title, [int]$Expected, [scriptblock]$IsRunning, [scriptblock]$Detail) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $nextFact = 0
    while (& $IsRunning) {
        $sec = $sw.Elapsed.TotalSeconds
        if ($sec -ge $nextFact) { $script:FactIndex = ($script:FactIndex + 1) % $Facts.Count; $nextFact = $sec + 9 }
        $pct = [int][Math]::Min(95, 100 * $sec / [Math]::Max(1, $Expected))
        $d = ""
        if ($Detail) { $d = [string](& $Detail) }
        if ($d.Length -gt 70) { $d = $d.Substring(0, 70) + "..." }
        $status = "{0}:{1:00} so far   {2}" -f [int][Math]::Floor($sw.Elapsed.TotalMinutes), $sw.Elapsed.Seconds, $d
        Write-Progress -Id 1 -Activity "Step $n of $TotalSteps : $title" -Status $status `
            -PercentComplete $pct -CurrentOperation ("Did you know? " + $Facts[$script:FactIndex])
        Start-Sleep -Milliseconds 400
    }
    Write-Progress -Id 1 -Activity "Step $n of $TotalSteps : $title" -Completed
    return $sw.Elapsed
}

# Runs a program hidden, sending its output to a file, with a progress bar.
# Returns @{ Code; Took; Output }.
function Invoke-WithProgress([int]$n, [string]$title, [int]$Expected, [string]$Exe, [string]$Arguments, [string]$StdinFile = "") {
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    $sp = @{ FilePath = $Exe; ArgumentList = $Arguments; WindowStyle = "Hidden"; PassThru = $true
             RedirectStandardOutput = $out; RedirectStandardError = $err }
    if ($StdinFile) { $sp.RedirectStandardInput = $StdinFile }
    $p = Start-Process @sp
    $null = $p.Handle   # keeps the exit code readable
    $detail = {
        try {
            $last = Get-Content $out -Tail 3 -ErrorAction SilentlyContinue |
                    ForEach-Object { ($_ -replace '[^\x20-\x7E]', ' ').Trim() } | Where-Object { $_ } | Select-Object -Last 1
            if ($last) { "- $last" } else { "" }
        } catch { "" }
    }.GetNewClosure()
    $alive = { -not $p.HasExited }.GetNewClosure()
    $took = Show-ProgressWhile $n $title $Expected $alive $detail
    $p.WaitForExit()
    $text = ((Get-Content $out -Raw -ErrorAction SilentlyContinue) + (Get-Content $err -Raw -ErrorAction SilentlyContinue))
    Add-Log "----- $title ($Exe $Arguments) exit=$($p.ExitCode)`r`n$text"
    Remove-Item $out, $err -ErrorAction SilentlyContinue
    return @{ Code = $p.ExitCode; Took = $took; Output = $text }
}

# Waits until the USBasp is plugged in, or the pupil presses S to skip.
function Wait-ForUsbasp([string]$why) {
    if (Test-UsbaspPlugged) { return $true }
    if (-not $Interactive) { return $false }
    Write-Host ""
    Write-Host "  >>> Plug in your USBasp now. <<<" -ForegroundColor Yellow
    Write-Host "      $why" -ForegroundColor Yellow
    Write-Host "      (No USBasp with you? Press S to skip.)" -ForegroundColor DarkGray
    $dots = 0
    while ($true) {
        if (Test-UsbaspPlugged) { Write-Host "`r      USBasp found!                     " -ForegroundColor Green; return $true }
        if (Test-KeyPressed "S") { Write-Host "`r      Skipped.                          " -ForegroundColor DarkGray; return $false }
        $dots = ($dots + 1) % 4
        Write-Host -NoNewline ("`r      Waiting for the USBasp" + ("." * $dots) + "   ")
        Start-Sleep -Milliseconds 500
    }
}

Show-Banner
if ($Resume) {
    Write-Host "  Welcome back! Setup is continuing where it left off." -ForegroundColor Green
}
# This run replaces any pending "continue after restart" entry.
Unregister-ScheduledTask -TaskName $ResumeTask -Confirm:$false -ErrorAction SilentlyContinue
Remove-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "AVR-Setup" -ErrorAction SilentlyContinue

# --- Step 1: the USBasp -----------------------------------------------------
Show-Step 1 "Get your USBasp ready"
$hadUsbasp = Wait-ForUsbasp "Setup will test it at the end."
if ($hadUsbasp) { Show-Done "USBasp is plugged in" ([TimeSpan]::Zero) }

# --- Step 2: Windows parts (administrator) ------------------------------------
Show-Step 2 "Windows parts (WSL, USB sharing)"
$taskOk = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
if (-not $env:AVR_TEST_SKIP_ADMIN -and (-not (Test-WslReady) -or -not (Test-Path $Usbipd) -or -not (Test-PolicyPresent) -or -not $taskOk -or -not (Test-Path $Helper))) {
    Write-Host "     Windows will ask for permission. Click YES." -ForegroundColor Yellow
    $statusPath = Join-Path $env:TEMP "avr-setup-status.txt"
    Set-Content -Path $statusPath -Value "Starting..." -Encoding UTF8
    try {
        $p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList `
             "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Mode admin -StatusFile `"$statusPath`""
    } catch {
        Fail "Permission was not given. Run the install command again and click YES (a teacher may need to type a password)."
    }
    $readStatus = { Get-Content $statusPath -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^EXIT ' } | Select-Object -Last 1 }.GetNewClosure()
    $isRunning  = { -not (Get-Content $statusPath -ErrorAction SilentlyContinue | Where-Object { $_ -match '^EXIT ' }) -and -not $p.HasExited }.GetNewClosure()
    $adminDetail = { "- " + (& $readStatus) }.GetNewClosure()
    $took = Show-ProgressWhile 2 "Windows parts (WSL, USB sharing)" 150 $isRunning $adminDetail
    $exitLine = Get-Content $statusPath -ErrorAction SilentlyContinue | Where-Object { $_ -match '^EXIT ' } | Select-Object -Last 1
    $code = if ($exitLine) { [int]($exitLine -replace 'EXIT ', '') } else { $p.WaitForExit(); $p.ExitCode }
    Add-Log "----- admin part exit=$code`r`n$((Get-Content $statusPath -Raw -ErrorAction SilentlyContinue))"
    if ($code -ne 0 -and $code -ne 3010) { Fail "The Windows part of setup failed (code $code). Last step: $(& $readStatus)" }
    Show-Done "Windows parts installed" $took

    if ($code -eq 3010) {
        # Continue automatically at the next sign-in. A scheduled task starts
        # within seconds of sign-in; "RunOnce" can wait two minutes or more.
        $resumeScript = if (Test-Path $SelfCopy) { $SelfCopy } else { $PSCommandPath }
        $me = "$env:USERDOMAIN\$env:USERNAME"
        $a  = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$resumeScript`" -Resume"
        $t  = New-ScheduledTaskTrigger -AtLogOn -User $me
        $pr = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
        $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
        try {
            Register-ScheduledTask -TaskName $ResumeTask -Action $a -Trigger $t -Principal $pr -Settings $st -Force -ErrorAction Stop | Out-Null
        } catch {
            Set-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "AVR-Setup" `
                -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$resumeScript`" -Resume"
        }
        Write-Host ""
        Write-Host "  The computer must RESTART to finish turning on Linux." -ForegroundColor Yellow
        Write-Host "  After the restart, sign in again: setup continues by itself" -ForegroundColor Yellow
        Write-Host "  in about 10 seconds." -ForegroundColor Yellow
        Wait-Enter "`n  Save your work, then press Enter to restart"
        if ($Interactive) { Restart-Computer -Force }
        exit 0
    }
} else {
    Show-Skip "Windows parts"
}
if (-not (Test-WslReady)) { Fail "WSL is not working yet. Restart the computer and run the install command again." }

# --- Step 3: Ubuntu ----------------------------------------------------------
Show-Step 3 "Download Linux (Ubuntu)"
# Answer Ubuntu's one-time "share usage data?" question with No, so it never asks.
$ck = "HKCU:\Software\Canonical\Ubuntu"
if (-not (Get-ItemProperty $ck -Name UbuntuInsightsConsent -ErrorAction SilentlyContinue)) {
    New-Item $ck -Force | Out-Null
    New-ItemProperty $ck -Name UbuntuInsightsConsent -Value 0 -PropertyType DWord -Force | Out-Null
}
$have = (& wsl.exe --list --quiet 2>$null) | ForEach-Object { $_.Trim() } | Where-Object { $_ }
if ($have -notcontains $Distro) {
    $args2 = "--install Ubuntu --no-launch --web-download"
    if ($Distro -ne "Ubuntu") { $args2 += " --name $Distro" }
    $r = Invoke-WithProgress 3 "Download Linux (Ubuntu)" 120 "wsl.exe" $args2
    $have = (& wsl.exe --list --quiet 2>$null) | ForEach-Object { $_.Trim() }
    if ($have -notcontains $Distro) { Fail "Ubuntu did not install. Check the internet connection and run the install command again." }
    Show-Done "Ubuntu installed" $r.Took
} else {
    Show-Skip "Ubuntu"
}

# --- Step 4: inside Ubuntu ---------------------------------------------------
Show-Step 4 "Install the AVR tools"
$linuxUser = ($env:USERNAME.ToLower() -replace '[^a-z0-9_-]', '') -replace '^[^a-z_]+', ''
if (-not $linuxUser) { $linuxUser = "student" }

$LinuxScript = @'
set -e
export DEBIAN_FRONTEND=noninteractive
WANT="$1"
CHANGED=0
first_user() { getent passwd | grep -Ev '/nologin|/false|/sync' | awk -F: '$3>=1000 && $3<65534 {print $1; exit}'; }

# A Linux user with no password and password-free sudo, so pupils are never
# stopped by a password prompt. Only made when Ubuntu has no user yet.
if [ -z "$(first_user)" ]; then
  echo "Creating Linux user $WANT"
  useradd -m -s /bin/bash -G adm,cdrom,sudo,dip,plugdev,dialout "$WANT"
  passwd -d "$WANT" >/dev/null
  echo "$WANT ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-avr-setup
  chmod 440 /etc/sudoers.d/90-avr-setup
fi
U="$(first_user)"
usermod -aG plugdev,dialout "$U"

touch /etc/wsl.conf
if ! grep -q '^\[user\]' /etc/wsl.conf; then printf '\n[user]\ndefault=%s\n' "$U" >> /etc/wsl.conf; CHANGED=1; fi
if ! grep -q '^systemd=true' /etc/wsl.conf; then
  if grep -q '^\[boot\]' /etc/wsl.conf; then sed -i '/^\[boot\]/a systemd=true' /etc/wsl.conf
  else printf '\n[boot]\nsystemd=true\n' >> /etc/wsl.conf; fi
  CHANGED=1
fi

echo "Downloading the AVR tools"
APT="-o DPkg::Lock::Timeout=600 -o Dpkg::Use-Pty=0 -y"
for TRY in 1 2 3; do   # retry: school Wi-Fi drops out
  apt-get $APT update && apt-get $APT install gcc-avr binutils-avr avr-libc avrdude gdb-avr make usbutils git && break
  [ $TRY = 3 ] && { echo 'Download failed 3 times'; exit 1; }
  echo 'Download problem - trying again in 15 seconds...'; sleep 15
done

echo "Allowing the USBasp to be used without sudo"
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="16c0", ATTR{idProduct}=="05dc", MODE="0666"' > /etc/udev/rules.d/99-usbasp.rules
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --attr-match=idVendor=16c0 2>/dev/null || true

echo "Testing the compiler"
T=$(mktemp -d)
printf '#include <avr/io.h>\nint main(void){DDRB=1;for(;;){}}\n' > "$T/a.c"
avr-gcc -mmcu=atmega328p -Os "$T/a.c" -o "$T/a.elf"
avr-objcopy -O ihex "$T/a.elf" "$T/a.hex"
rm -rf "$T"
echo "AVR-COMPILER-OK"

# The class labs, in the pupil's Linux home folder. Left alone if already there.
# A failed download doesn't stop the setup: running the installer again retries it.
H="$(getent passwd "$U" | cut -d: -f6)"
if [ -d "$H/robotics_labs" ]; then
  echo "LABS-OK robotics_labs is already there"
else
  echo "Downloading the robotics labs"
  for TRY in 1 2 3; do
    if sudo -u "$U" -H git clone -q https://github.com/capnkeith/robotics_labs.git "$H/robotics_labs"; then
      echo "LABS-OK robotics_labs downloaded"; break
    fi
    rm -rf "$H/robotics_labs"
    [ $TRY = 3 ] && echo "LABS-FAILED" || sleep 10
  done
fi

# Ubuntu's own first-start setup, done now with no questions.
if [ -x /usr/lib/wsl/wsl-setup ]; then echo "Finishing Ubuntu setup"; /usr/lib/wsl/wsl-setup < /dev/null || true; fi
exit $((CHANGED * 10))
'@
$shFile = Join-Path $env:TEMP "avr-setup-linux.sh"
[IO.File]::WriteAllText($shFile, "`n" + ($LinuxScript -replace "`r", ""), (New-Object Text.UTF8Encoding $false))
$r = Invoke-WithProgress 4 "Install the AVR tools" 150 "wsl.exe" "-d $Distro -u root -- bash -s -- $linuxUser" $shFile
Remove-Item $shFile -ErrorAction SilentlyContinue
if (($r.Code -ne 0 -and $r.Code -ne 10) -or $r.Output -notmatch "AVR-COMPILER-OK") {
    Fail "Installing the AVR tools inside Ubuntu failed. Check the internet connection and run the install command again."
}
# Ubuntu's first-start setup is done: don't run it again when the pupil opens Ubuntu.
$lxss = Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss" -ErrorAction SilentlyContinue |
        Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq $Distro }
if ($lxss) { Set-ItemProperty $lxss.PSPath -Name RunOOBE -Value 0 }
if ($r.Code -eq 10) { & wsl.exe --terminate $Distro | Out-Null }   # apply new settings
Show-Done "avr-gcc, avrdude and friends installed" $r.Took
$labsOk = $r.Output -match "LABS-OK"
if ($labsOk) { Show-Done "robotics_labs is in your Ubuntu home folder" ([TimeSpan]::Zero) }
else { Write-Host "  The robotics labs did not download. Run the install command again later." -ForegroundColor Yellow }

# Start the USBasp helper now (it also starts by itself at every sign-in).
$running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
           Where-Object { $_.CommandLine -like "*usbasp-wsl.ps1*" }
if (-not $running -and (Test-Path $Helper)) {
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`"" -WindowStyle Hidden
}

# --- Step 5: test the USBasp -------------------------------------------------
Show-Step 5 "Test the USBasp"
$usbOk = $false
if (Wait-ForUsbasp "Plug it in to test it.") {
    # Keep Ubuntu running while the helper attaches the USBasp, then ask avrdude.
    $keep = Start-Process wsl.exe -ArgumentList "-d $Distro -- sleep 60" -WindowStyle Hidden -PassThru
    $testState = @{ Done = $false; Avr = ""; Clock = [Diagnostics.Stopwatch]::StartNew(); Distro = $Distro; HwId = $HwId }
    $testCheck = {
        if ($testState.Done -or $testState.Clock.Elapsed.TotalSeconds -gt 40) { return $false }
        if (& wsl.exe -d $testState.Distro -- lsusb 2>$null | Select-String -SimpleMatch $testState.HwId) {
            $testState.Avr = (cmd.exe /c "wsl.exe -d $($testState.Distro) -- avrdude -c usbasp -p m328p 2>&1" | Out-String)
            $testState.Done = $true
            return $false
        }
        return $true
    }.GetNewClosure()
    $tested = Show-ProgressWhile 5 "Test the USBasp" 15 $testCheck { "- connecting the USBasp to Linux" }
    $avr = $testState.Avr
    Add-Log "----- avrdude test`r`n$avr"
    try { Stop-Process -Id $keep.Id -ErrorAction SilentlyContinue } catch {}
    if ($avr -match "Device signature") {
        Show-Done "USBasp works, and it found your chip!" $tested; $usbOk = $true
    } elseif ($avr -match "target does not answer|initialization failed|rc=-1") {
        Show-Done "USBasp works! (No chip is connected to it right now - that's fine.)" $tested; $usbOk = $true
    } elseif ($avr) {
        Write-Host "     USBasp answered, but something looks odd:" -ForegroundColor Yellow
        Write-Host ($avr.Trim() -replace '(?m)^', '       ') -ForegroundColor DarkGray
    } else {
        Write-Host "     The USBasp did not reach Linux yet. Unplug it, plug it back in," -ForegroundColor Yellow
        Write-Host "     open Ubuntu and wait 5 seconds, then try:  avrdude -c usbasp -p m328p" -ForegroundColor Yellow
    }
} else {
    Write-Host "     Skipped. When you have your USBasp: plug it in, open Ubuntu, wait 5 seconds." -ForegroundColor DarkGray
}

Write-Progress -Id 1 -Activity "AVR setup" -Completed
Add-Log "===== finished $(Get-Date) usbOk=$usbOk labsOk=$labsOk"
Write-Host ""
Write-Host "  =============================================" -ForegroundColor Green
Write-Host "     ALL DONE!" -ForegroundColor Green
Write-Host "  =============================================" -ForegroundColor Green
Write-Host ""
Write-Host "  To start: open the Start menu and click 'Ubuntu'."
Write-Host "  Your labs are in:      ~/robotics_labs     (cd robotics_labs)"
Write-Host "  Test the programmer:   avrdude -c usbasp -p m328p"
Write-Host ""
Wait-Enter "  Press Enter to close"
exit 0
