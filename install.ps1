# ---------------------------------------------------------------------------
#  AVR tools + USBasp for WSL - one-click installer
#
#  Start page: https://github.com/capnkeith/one-world-montessori/tree/avr-setup
#  (copy the command there, paste into PowerShell, press Enter). Click "Yes" when Windows asks.
#  It installs: WSL + Ubuntu, avr-gcc, avrdude, usbipd-win, and a hidden
#  helper that connects the USBasp to Ubuntu automatically, every time.
#  Safe to run again: it skips anything that is already done.
# ---------------------------------------------------------------------------
param([string]$Mode = "user")

$ErrorActionPreference = "Continue"   # native tools write warnings to stderr; we check results ourselves
$env:WSL_UTF8 = "1"
$Distro    = if ($env:AVR_DISTRO) { $env:AVR_DISTRO } else { "Ubuntu" }
$Home2     = Join-Path $env:ProgramData "AVR-Setup"
$Helper    = Join-Path $Home2 "usbasp-wsl.ps1"
$SelfCopy  = Join-Path $Home2 "install.ps1"
$TaskName  = "USBasp to WSL"
$HwId      = "16c0:05dc"
$Usbipd    = Join-Path $env:ProgramFiles "usbipd-win\usbipd.exe"

function Say($msg, $color = "Cyan") { Write-Host ""; Write-Host ">> $msg" -ForegroundColor $color }
function Fail($msg) {
    Write-Host ""
    Write-Host "  PROBLEM: $msg" -ForegroundColor Red
    Write-Host "  Show this screen to your teacher." -ForegroundColor Yellow
    Write-Host "  (Details are saved in $env:TEMP\avr-setup.log)" -ForegroundColor DarkGray
    if ($Mode -ne "admin") { if (-not $env:AVR_TEST_NOPAUSE) { Read-Host "`n  Press Enter to close" | Out-Null } }
    exit 1
}

function Test-WslReady {
    try { & wsl.exe --version *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}
function Test-PolicyPresent {
    if (-not (Test-Path $Usbipd)) { return $false }
    return [bool](& $Usbipd policy list 2>$null | Select-String -SimpleMatch $HwId)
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
    Start-Sleep -Seconds 3
}
'@

# ===========================================================================
#  ADMIN PART - things that need "Yes" on the permission prompt.
#  Everything here is for the whole computer, so every pupil who signs in
#  gets the USBasp connected automatically.
# ===========================================================================
if ($Mode -eq "admin") {
    Start-Transcript -Path (Join-Path $env:TEMP "avr-setup-admin.log") -Append | Out-Null
    $reboot = $false
    New-Item -ItemType Directory -Force $Home2 | Out-Null
    Copy-Item -LiteralPath $PSCommandPath -Destination $SelfCopy -Force -ErrorAction SilentlyContinue
    Set-Content -Path $Helper -Value $HelperText -Encoding UTF8

    if (-not (Test-WslReady)) {
        Say "Installing WSL (Windows Subsystem for Linux)..."
        & wsl.exe --install --no-distribution --web-download
        $reboot = $true
    }
    foreach ($f in "VirtualMachinePlatform", "Microsoft-Windows-Subsystem-Linux") {
        $st = (Get-WindowsOptionalFeature -Online -FeatureName $f).State
        if ($st -ne "Enabled") {
            Say "Turning on Windows feature $f..."
            Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart | Out-Null
            $reboot = $true
        }
    }

    if (-not (Test-Path $Usbipd)) {
        Say "Installing usbipd-win (shares USB devices with Linux)..."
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
        if (-not (Test-Path $Usbipd)) { Stop-Transcript | Out-Null; exit 2 }
    }

    if (-not (Test-PolicyPresent)) {
        Say "Allowing the USBasp to be shared with Linux..."
        & $Usbipd policy add --effect Allow --operation AutoBind --hardware-id $HwId
    }

    Say "Setting up the automatic USBasp connection..."
    $action    = New-ScheduledTaskAction -Execute "conhost.exe" `
                   -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`""
    $trigger   = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId "S-1-5-32-545" -RunLevel Limited   # every user
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
                   -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
        -Settings $settings -Description "Connects a USBasp programmer to WSL automatically." -Force | Out-Null

    Stop-Transcript | Out-Null
    if ($reboot) { exit 3010 } else { exit 0 }
}

# ===========================================================================
#  USER PART - runs as the pupil (Linux is installed per Windows user).
# ===========================================================================
Start-Transcript -Path (Join-Path $env:TEMP "avr-setup.log") -Append | Out-Null
if (-not $env:AVR_TEST_NOPAUSE) { Clear-Host }
Write-Host "=============================================" -ForegroundColor Green
Write-Host "   AVR + USBasp setup  -  please wait..."       -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green

# Remove a pending "resume after restart" entry, if this run is that resume.
Remove-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "AVR-Setup" -ErrorAction SilentlyContinue

# 1) Admin part, only if something is missing.
$taskOk = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
if (-not $env:AVR_TEST_SKIP_ADMIN -and (-not (Test-WslReady) -or -not (Test-Path $Usbipd) -or -not (Test-PolicyPresent) -or -not $taskOk -or -not (Test-Path $Helper))) {
    Say "Windows will ask for permission. Click YES." "Yellow"
    try {
        $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode admin" -Verb RunAs -Wait -PassThru
    } catch {
        Fail "Permission was not given. Run the installer again and click YES (a teacher may need to type a password)."
    }
    if ($p.ExitCode -eq 3010) {
        $resume = if (Test-Path $SelfCopy) { $SelfCopy } else { $PSCommandPath }
        Set-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "AVR-Setup" -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$resume`""
        Say "Part 1 is done. The computer must RESTART now." "Yellow"
        Write-Host "   After the restart, sign in again and setup continues by itself." -ForegroundColor Yellow
        Read-Host "`n   Save your work, then press Enter to restart" | Out-Null
        Restart-Computer -Force
        exit 0
    }
    if ($p.ExitCode -ne 0) { Fail "Windows setup step failed (code $($p.ExitCode))." }
}
if (-not (Test-WslReady)) { Fail "WSL is not working yet. Restart the computer and run the installer again." }

# 2) Ubuntu.
# Answer Ubuntu's one-time "share usage data?" question with No, so it never asks.
$ck = "HKCU:\Software\Canonical\Ubuntu"
if (-not (Get-ItemProperty $ck -Name UbuntuInsightsConsent -ErrorAction SilentlyContinue)) {
    New-Item $ck -Force | Out-Null
    New-ItemProperty $ck -Name UbuntuInsightsConsent -Value 0 -PropertyType DWord -Force | Out-Null
}

$have = (& wsl.exe --list --quiet 2>$null) | ForEach-Object { $_.Trim() } | Where-Object { $_ }
if ($have -notcontains $Distro) {
    Say "Downloading and installing Ubuntu (this takes a few minutes)..."
    $args2 = @("--install", "Ubuntu", "--no-launch", "--web-download")
    if ($Distro -ne "Ubuntu") { $args2 += @("--name", $Distro) }
    & wsl.exe @args2
    $have = (& wsl.exe --list --quiet 2>$null) | ForEach-Object { $_.Trim() }
    if ($have -notcontains $Distro) { Fail "Ubuntu did not install. Check the internet connection and run the installer again." }
}

# 3) Inside Ubuntu: user account, AVR tools, USB permission.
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
  echo ">> Creating Linux user $WANT"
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

echo ">> Installing AVR tools (avr-gcc, avrdude, ...)"
APT="-o DPkg::Lock::Timeout=600 -q -y"
for TRY in 1 2 3; do   # retry: school Wi-Fi drops out
  apt-get $APT update && apt-get $APT install gcc-avr binutils-avr avr-libc avrdude gdb-avr make usbutils && break
  [ $TRY = 3 ] && { echo 'Download failed 3 times'; exit 1; }
  echo 'Download problem - trying again in 15 seconds...'; sleep 15
done

echo ">> Allowing the USBasp to be used without sudo"
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="16c0", ATTR{idProduct}=="05dc", MODE="0666"' > /etc/udev/rules.d/99-usbasp.rules
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --attr-match=idVendor=16c0 2>/dev/null || true

echo ">> Testing the compiler"
T=$(mktemp -d)
printf '#include <avr/io.h>\nint main(void){DDRB=1;for(;;){}}\n' > "$T/a.c"
avr-gcc -mmcu=atmega328p -Os "$T/a.c" -o "$T/a.elf"
avr-objcopy -O ihex "$T/a.elf" "$T/a.hex"
rm -rf "$T"
echo "AVR-COMPILER-OK"
exit $((CHANGED * 10))
'@
Say "Setting up Ubuntu..."
$OutputEncoding = New-Object System.Text.UTF8Encoding $false   # no BOM, or bash misreads line 1
("`n" + ($LinuxScript -replace "`r", "")) | & wsl.exe -d $Distro -u root -- bash -s -- $linuxUser
$code = $LASTEXITCODE
if ($code -ne 0 -and $code -ne 10) { Fail "Installing the AVR tools inside Ubuntu failed. Check the internet connection and run the installer again." }
# Run Ubuntu's own first-start setup now, with no keyboard input, and mark it
# done - so the first time a pupil opens Ubuntu there are no questions at all.
$lxss = Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss" |
        Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq $Distro }
if ($lxss -and (Get-ItemProperty $lxss.PSPath).RunOOBE -eq 1) {
    & wsl.exe -d $Distro -u root -- test -x /usr/lib/wsl/wsl-setup
    if ($LASTEXITCODE -eq 0) {
        & wsl.exe -d $Distro -u root -- bash -c "/usr/lib/wsl/wsl-setup < /dev/null"
    }
    Set-ItemProperty $lxss.PSPath -Name RunOOBE -Value 0
}
if ($code -eq 10) { & wsl.exe --terminate $Distro | Out-Null }   # apply new settings

# 4) Start the USBasp helper now (it also starts by itself at every sign-in).
$running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
           Where-Object { $_.CommandLine -like "*usbasp-wsl.ps1*" }
if (-not $running) {
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`"" -WindowStyle Hidden
}

# 5) Final check with the USBasp, if one is plugged in.
Say "Checking the USBasp..."
$plugged = [bool](& $Usbipd list 2>$null | Select-String -SimpleMatch $HwId)
$usbMsg = "Not plugged in right now - that is OK. It will connect by itself when you plug it in."
if ($plugged) {
    & wsl.exe -d $Distro -- true | Out-Null          # make sure Ubuntu is running
    $seen = $false
    for ($i = 0; $i -lt 20 -and -not $seen; $i++) {
        Start-Sleep -Seconds 1
        $seen = [bool](& wsl.exe -d $Distro -- lsusb 2>$null | Select-String -SimpleMatch $HwId)
    }
    $usbMsg = if ($seen) { "USBasp is connected to Ubuntu. " } else { "USBasp did not show up in Ubuntu yet. Unplug it, plug it back in, and wait 5 seconds." }
}

Stop-Transcript | Out-Null
Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "   ALL DONE!" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host "   USBasp: $usbMsg"
Write-Host ""
Write-Host "   To start: open the Start menu and click 'Ubuntu'."
Write-Host "   Test the programmer:   avrdude -c usbasp -p m328p"
Write-Host ""
if (-not $env:AVR_TEST_NOPAUSE) { Read-Host "   Press Enter to close" | Out-Null }
exit 0
