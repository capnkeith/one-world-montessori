# Set up AVR programming

Do this **once** on your computer. It takes about 5 minutes (plus one restart on a new computer).

**0.** **Plug your USBasp into the computer.** Setup tests it at the end.

**1.** Copy this command. Click the copy button on the right side of the box:

```powershell
iwr -useb https://raw.githubusercontent.com/capnkeith/one-world-montessori/avr-setup/install.ps1 -OutFile $env:TEMP\avr.ps1; powershell -ep Bypass -File $env:TEMP\avr.ps1
```

**2.** Press the **Windows** key, type **PowerShell**, and press **Enter**.

**3.** Press **Ctrl + V**, then press **Enter**.

**4.** If Windows asks *"Do you want to allow this app to make changes?"*, click **Yes**.

**5.** Watch the progress bar and read the fun facts while you wait. Don't close the window.
If it says the computer must **restart**, press **Enter** and sign in again. Setup carries on by itself about 10 seconds after you sign in.

**6.** When you see **ALL DONE!** and **USBasp works!**, you are finished.

---

## Every day after that

1. Plug in the USBasp.
2. Open the Start menu and click **Ubuntu**.
3. Wait 5 seconds. The USBasp connects by itself.
4. Test it: `avrdude -c usbasp -p m328p`
5. Your labs are in the **robotics_labs** folder: `cd robotics_labs`

## If something goes wrong

- Unplug the USBasp, plug it back in, and wait 5 seconds.
- Still broken? Run the install command again. You can run it as many times as you like.
- Still broken? Show the red **PROBLEM** message to your teacher.

---

## For teachers

**What it installs:**

- WSL and Ubuntu.
- `gcc-avr`, `avr-libc`, `binutils-avr`, `avrdude`, `gdb-avr`, `make` and `git`.
- The class labs: [robotics_labs](https://github.com/capnkeith/robotics_labs) is cloned into `~/robotics_labs` in Ubuntu. If that folder already exists, it is left alone.
- [usbipd-win](https://github.com/dorssel/usbipd-win), with a rule that allows sharing the USBasp (`16c0:05dc`).
- A udev rule in Ubuntu, so the kids don't need `sudo`.
- A scheduled task called **USBasp to WSL**. It runs at every sign-in, for every user. It starts a hidden helper that attaches the USBasp whenever it is plugged in and Ubuntu is running.

**Details:**

- **Who needs what:** WSL is installed separately for each Windows user. The usbipd and task parts are set up once for the whole computer. If a child isn't an administrator, a teacher types the admin password at the Yes prompt.
- **Ubuntu account:** if Ubuntu has no account yet, the installer creates one named after the Windows user. It has no password and can use `sudo` without one, so the kids are never stopped by a password prompt.
- **Logs:** `%TEMP%\avr-setup.log` has everything, including the Linux output. The part that needs administrator rights goes to `%TEMP%\avr-setup-admin.log`.
- **Things it can't fix:** virtualization turned off in the BIOS, or a school network that blocks GitHub, winget or `archive.ubuntu.com`.
- **Why the command downloads first:** it saves the script to a file and runs it with `-ExecutionPolicy Bypass`. Windows Defender can silently stop `iwr | iex`, and a new Windows PC refuses to run downloaded scripts by default.

**To remove it:**

- In admin PowerShell:
  `Unregister-ScheduledTask "USBasp to WSL" -Confirm:$false; Remove-Item C:\ProgramData\AVR-Setup -Recurse`
- Then uninstall usbipd-win from *Settings > Apps*.
- Then remove Ubuntu with `wsl --unregister Ubuntu`.
