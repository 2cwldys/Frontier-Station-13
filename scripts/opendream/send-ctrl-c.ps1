<#
.SYNOPSIS
    Sends Ctrl+C to the console window of one process, as if someone pressed it there.

.DESCRIPTION
    Used by opendream-stop-all.ps1 to stop the game server and the account service the way closing
    them by hand with Ctrl+C does: run-opendream.ps1's finally block then stops the Discord status bot.
    It has to run as a process of its own: attaching to another console detaches this one from its own.
    Exit code: 0 sent, 2 could not attach to that console, 3 could not send.

.PARAMETER TargetPid
    A process attached to the console to interrupt (every process on that console receives it).
#>
param([Parameter(Mandatory = $true)][int]$TargetPid)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FS13CtrlC {
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool FreeConsole();
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool AttachConsole(uint pid);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleCtrlHandler(IntPtr handler, bool add);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GenerateConsoleCtrlEvent(uint ctrlEvent, uint group);
}
'@
[void][FS13CtrlC]::FreeConsole()
if (-not [FS13CtrlC]::AttachConsole([uint32]$TargetPid)) { exit 2 }
# Ignore the Ctrl+C here, so only the target console's processes act on it.
[void][FS13CtrlC]::SetConsoleCtrlHandler([IntPtr]::Zero, $true)
$sent = [FS13CtrlC]::GenerateConsoleCtrlEvent(0, 0)
Start-Sleep -Milliseconds 500
[void][FS13CtrlC]::FreeConsole()
if ($sent) { exit 0 } else { exit 3 }
