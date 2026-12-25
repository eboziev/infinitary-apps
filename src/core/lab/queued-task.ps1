# Whether a setting or a state of Windows keeps a task Queued without starting it, and what the
# work's own start code answers meanwhile. Everything here is a stand-in; no app is installed.
$ErrorActionPreference = 'Continue'
$ev = "$env:RUNNER_TEMP\evidence"
$lab = "$env:RUNNER_TEMP\lab"
New-Item -ItemType Directory -Force $ev, $lab | Out-Null
$probe = (Resolve-Path "$PSScriptRoot\probe.mjs").Path
$node = (Get-Command node).Source
$me = "$env:USERDOMAIN\$env:USERNAME"
$label = 'com.getinfinitary.infinitary.dev.work'
$log = 'Microsoft-Windows-TaskScheduler/Operational'
wevtutil sl $log /e:true
$service = New-Object -ComObject Schedule.Service
$service.Connect()
$root = $service.GetFolder('\')
$names = @{ 0 = 'Unknown'; 1 = 'Disabled'; 2 = 'Queued'; 3 = 'Ready'; 4 = 'Running' }

function Say($what, $value) {
  $line = [ordered]@{ at = (Get-Date).ToString('HH:mm:ss'); what = $what; value = $value } | ConvertTo-Json -Compress -Depth 6
  Write-Host $line
  Add-Content -Path "$ev\observations.jsonl" -Value $line
}
function StateOf($name) {
  try {
    $t = $root.GetTask($name)
    [ordered]@{ state = [int]$t.State; word = $names[[int]$t.State]; lastResult = ('0x{0:x}' -f $t.LastTaskResult); instances = $t.GetInstances(0).Count }
  } catch { [ordered]@{ state = 'not found' } }
}
function Ask([string[]]$words) {
  $said = & schtasks.exe @words 2>&1 | Out-String
  [ordered]@{ exit = $LASTEXITCODE; said = $said.Trim() }
}
function App($verb) { (& $node $probe $verb "$lab\work" $me 2>&1 | Out-String).Trim() }
function Ids($name, $since) {
  $found = Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $since } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -like "*$name*" } | Sort-Object TimeCreated
  @($found | ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id) $(($_.Message -split "`n")[0].Trim())" })
}
function Xml($command, $arguments, $policy, $extra = '') {
  @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers />
  <Principals><Principal id="Author"><UserId>$me</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings><MultipleInstancesPolicy>$policy</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>$extra<ExecutionTimeLimit>PT0S</ExecutionTimeLimit></Settings>
  <Actions Context="Author"><Exec><Command>$command</Command><Arguments>$arguments</Arguments></Exec></Actions>
</Task>
"@
}
function Register($name, $xml) {
  $file = "$lab\$name.xml"
  [System.IO.File]::WriteAllText($file, $xml, [System.Text.Encoding]::Unicode)
  Ask @('/Create', '/TN', $name, '/XML', $file, '/F')
}
function Remove($name) { Ask @('/End', '/TN', $name) | Out-Null; Ask @('/Delete', '/TN', $name, '/F') | Out-Null }

Say 'machine' ([ordered]@{ os = (Get-CimInstance Win32_OperatingSystem).Caption; build = [System.Environment]::OSVersion.Version.ToString(); me = $me; session = (Get-Process -Id $PID).SessionId; sessions = (query session 2>&1 | Out-String).Trim(); battery = @(Get-CimInstance Win32_Battery).Count })
Say 'quota settings' ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Configuration' -ErrorAction SilentlyContinue | Select-Object Tasks* | ConvertTo-Json -Compress))

# The person's hand on the mouse, so Windows never finds this machine idle.
Add-Type -Namespace Lab -Name Mouse -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(int f, int x, int y, int d, int e);'
function Rest($seconds) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) { [Lab.Mouse]::mouse_event(1, 2, 0, 0, 0); [Lab.Mouse]::mouse_event(1, -2, 0, 0, 0); Start-Sleep 2 }
}
function Until($from, $seconds) { $left = $seconds - ((Get-Date) - $from).TotalSeconds; if ($left -gt 0) { Rest $left } }
function Runs { if (Test-Path "$lab\work-runs.txt") { @(Get-Content "$lab\work-runs.txt") } else { @() } }

# 1. The work's own start code, on a task Windows accepts and keeps queued.
$env:QUEUE_IT = '1'
$from = Get-Date
Say 'set up' (App 'set-up')
Say 'task' (StateOf $label)
Say 'schtasks query' (Ask @('/Query', '/TN', $label))
Until $from 60
Say '1 minute: state' (App 'state')
Say '1 minute: task' (StateOf $label)
Say 'set up again' (App 'set-up')
Say 'task after set up again' (StateOf $label)
Say 'restart' (App 'restart')
Say 'task after restart' (StateOf $label)
Until $from 600
Say '10 minutes: state' (App 'state')
Say '10 minutes: task' (StateOf $label)
Say '10 minutes: runs that began' (Runs)
Say 'events' (Ids $label $from)

# 2. What does and does not get it going while the cause stays.
Say 'ended' (Ask @('/End', '/TN', $label)); Say 'task after end' (StateOf $label)
Say 'asked to run again' (Ask @('/Run', '/TN', $label)); Rest 10
Say 'task after end and run' (StateOf $label)
Say 'runs that began' (Runs)
$direct = Get-Date
Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = "`"$node`" `"$probe`" hold `"$lab\work`"" } | Select-Object ReturnValue, ProcessId | ConvertTo-Json -Compress | ForEach-Object { Say 'started outside the task' $_ }
Rest 10
Say 'app after the direct start' (App 'state')
Say 'task after the direct start' (StateOf $label)
Rest 70
Say 'task a minute after the direct start' (StateOf $label)
Say 'runs that began by then' (Runs)

# 3. The cause goes: the same entry with the condition off, while the direct run holds the folder, then without it.
$env:QUEUE_IT = ''
$off = Get-Date
[System.IO.File]::WriteAllText("$lab\work\$label.xml", [System.IO.File]::ReadAllText("$lab\work\$label.xml", [System.Text.Encoding]::Unicode).Replace('<RunOnlyIfIdle>true', '<RunOnlyIfIdle>false'), [System.Text.Encoding]::Unicode)
Say 'registered with the condition off' (Ask @('/Create', '/TN', $label, '/XML', "$lab\work\$label.xml", '/F'))
Rest 75
Say 'runs that began with the condition off' (Runs)
Say 'task with the condition off' (StateOf $label)
Get-Process node -ErrorAction SilentlyContinue | Stop-Process -Force
Rest 75
Say 'a minute after the direct run ended' ([ordered]@{ task = (StateOf $label); app = (App 'state'); runs = (Runs) })
Remove $label
Get-Process node -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-Item -Recurse -Force "$lab\work" -ErrorAction SilentlyContinue

# 4. States of the person's session, on the work's entry as the app writes it.
function Try-State($what) {
  $since = Get-Date
  Say "${what}: set up" (App 'set-up')
  Say "${what}: task" (StateOf $label)
  Remove $label
  Get-Process node -ErrorAction SilentlyContinue | Stop-Process -Force
  Remove-Item -Recurse -Force "$lab\work" -ErrorAction SilentlyContinue
}
powercfg /setacvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD 100
powercfg /setacvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESPOLICY 1
powercfg /setactive SCHEME_CURRENT
Say 'energy saver asked for' ("exit $LASTEXITCODE")
Try-State 'energy saver asked for'
rundll32.exe user32.dll,LockWorkStation
Start-Sleep 5
Say 'locked: lock screen' (@(Get-Process LogonUI -ErrorAction SilentlyContinue).Count)
Try-State 'locked'
Say 'disconnect' ((& "$env:SystemRoot\System32\tsdiscon.exe" (Get-Process -Id $PID).SessionId /v 2>&1 | Out-String).Trim())
Start-Sleep 5
Say 'disconnect: sessions' (query session 2>&1 | Out-String).Trim()
Try-State 'disconnected'

# 5. Sixty runs of one plain task: how long a program takes to do anything, started by a task and started directly.
$pings = Xml 'C:\Windows\System32\ping.exe' '-n 6000 127.0.0.1' 'Parallel'
Register 'filler' $pings | Out-Null
$count = 0
foreach ($target in 0, 20, 40, 60) {
  while ($count -lt $target) { Ask @('/Run', '/TN', 'filler') | Out-Null; $count++ }
  Register 'plain' (Xml 'C:\Windows\System32\cmd.exe' "/c echo ran&gt;&quot;$lab\plain-$target.txt&quot;" 'IgnoreNew') | Out-Null
  $asked = Get-Date
  Ask @('/Run', '/TN', 'plain') | Out-Null
  Start-Process cmd.exe -ArgumentList "/c echo ran>`"$lab\direct-$target.txt`"" -WindowStyle Hidden
  foreach ($n in 1..60) { if ((Test-Path "$lab\plain-$target.txt") -and (Test-Path "$lab\direct-$target.txt")) { break }; Start-Sleep -Milliseconds 500 }
  Say "with $target runs going" ([ordered]@{ byTask = (Test-Path "$lab\plain-$target.txt"); directly = (Test-Path "$lab\direct-$target.txt"); waitedSeconds = [math]::Round(((Get-Date) - $asked).TotalSeconds, 1); task = (StateOf 'plain'); cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average; freeMemoryMB = [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1024) })
  Remove 'plain'
}
Remove 'filler'
Get-Process ping -ErrorAction SilentlyContinue | Stop-Process -Force
Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $from } -ErrorAction SilentlyContinue | Sort-Object TimeCreated | ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id) $(($_.Message -split "`n")[0].Trim())" } | Out-File "$ev\events.txt"
exit 0
