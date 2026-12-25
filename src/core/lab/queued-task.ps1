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

# 1. A control: the work's own start code, with nothing in the way.
Say 'control: set up' (App 'set-up')
Say 'control: task' (StateOf $label)
Say 'control: state' (App 'state')
Remove $label
Remove-Item -Recurse -Force "$lab\work" -ErrorAction SilentlyContinue
Start-Sleep 3

# 2. One ordinary task that starts another run each time it is asked and never ends any.
$from = Get-Date
Say 'filler registered' (Register 'filler' (Xml 'C:\Windows\System32\ping.exe' '-n 6000 127.0.0.1' 'Parallel'))
foreach ($n in 1..60) {
  $asked = Ask @('/Run', '/TN', 'filler')
  Start-Sleep -Milliseconds 400
  if ($n -in 1, 45, 48, 49, 50, 51, 52, 55, 60) {
    $t = $root.GetTask('filler'); $all = @($t.GetInstances(0))
    Say "filler asked $n times" ([ordered]@{ runExit = $asked.exit; taskState = $names[[int]$t.State]; instances = $all.Count; running = @($all | Where-Object { $_.State -eq 4 }).Count; queued = @($all | Where-Object { $_.State -eq 2 }).Count; pings = @(Get-Process ping -ErrorAction SilentlyContinue).Count })
  }
}

# 3. A plain task, a plain task with the highest privileges, and the work's own start, meanwhile.
Say 'plain registered' (Register 'plain' (Xml 'C:\Windows\System32\cmd.exe' "/c echo ran&gt;&quot;$lab\plain.txt&quot;" 'IgnoreNew'))
Say 'plain asked to run' (Ask @('/Run', '/TN', 'plain'))
$high = (Xml 'C:\Windows\System32\cmd.exe' "/c echo ran&gt;&quot;$lab\highest.txt&quot;" 'IgnoreNew').Replace('LeastPrivilege', 'HighestAvailable')
Say 'highest registered' (Register 'highest' $high)
Say 'highest asked to run' (Ask @('/Run', '/TN', 'highest'))
$workFrom = Get-Date
Say 'queued: set up' (App 'set-up')
Say 'queued: task' (StateOf $label)
Say 'queued: schtasks query' (Ask @('/Query', '/TN', $label))
Say 'queued: schtasks query exit alone' (Ask @('/Query', '/TN', $label, '/FO', 'CSV', '/NH'))
Say 'plain' ([ordered]@{ task = (StateOf 'plain'); ran = (Test-Path "$lab\plain.txt") })
Say 'highest' ([ordered]@{ task = (StateOf 'highest'); ran = (Test-Path "$lab\highest.txt") })
while (((Get-Date) - $workFrom).TotalSeconds -lt 60) { Start-Sleep 1 }
Say 'queued, 1 minute: state' (App 'state')
Say 'queued, 1 minute: task' (StateOf $label)
Say 'queued: set up again' (App 'set-up')
Say 'queued: task after set up again' (StateOf $label)
Say 'queued: restart' (App 'restart')
while (((Get-Date) - $workFrom).TotalSeconds -lt 600) { Start-Sleep 1 }
Say 'queued, 10 minutes: state' (App 'state')
Say 'queued, 10 minutes: task' (StateOf $label)
Say 'plain, 10 minutes' ([ordered]@{ task = (StateOf 'plain'); ran = (Test-Path "$lab\plain.txt") })
Say 'the work task events while queued' (Ids $label $workFrom)
Say 'the plain task events while queued' (Ids 'plain' $from)
Say 'event kinds since the filler began' (Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $from } -ErrorAction SilentlyContinue | Group-Object Id | ForEach-Object { "$($_.Name) x$($_.Count)" })

# 4. The filler goes: whether the work's task then starts by itself.
$gone = Get-Date
Remove 'filler'
Get-Process ping -ErrorAction SilentlyContinue | Stop-Process -Force
foreach ($n in 1..90) { if ($root.GetTask($label).State -eq 4) { break }; Start-Sleep 1 }
Say 'after the filler went' ([ordered]@{ seconds = [int]((Get-Date) - $gone).TotalSeconds; task = (StateOf $label); app = (App 'state'); events = (Ids $label $gone) })
Remove $label; Remove 'plain'; Remove 'highest'
Remove-Item -Recurse -Force "$lab\work" -ErrorAction SilentlyContinue

# 5. Conditions the work's task does not set, on a plain task.
foreach ($case in @(
    @{ name = 'only-when-idle'; extra = '<RunOnlyIfIdle>true</RunOnlyIfIdle><IdleSettings><Duration>PT10M</Duration><WaitTimeout>PT1H</WaitTimeout></IdleSettings>' },
    @{ name = 'no-network-condition-met'; extra = '<RunOnlyIfNetworkAvailable>true</RunOnlyIfNetworkAvailable>' })) {
  $since = Get-Date
  Register $case.name (Xml 'C:\Windows\System32\cmd.exe' '/c exit 0' 'IgnoreNew' $case.extra) | Out-Null
  $ran = Ask @('/Run', '/TN', $case.name)
  Start-Sleep 5
  Say $case.name ([ordered]@{ run = $ran; task = (StateOf $case.name); events = (Ids $case.name $since) })
  Remove $case.name
}

# 6. Energy saver, where this machine lets it be turned on.
Say 'energy saver settings' (powercfg /qh SCHEME_CURRENT SUB_ENERGYSAVER 2>&1 | Out-String).Trim()

# 7. The person's session disconnected, as after Remote Desktop closes: last, since the job sits in it.
if ((Get-Process -Id $PID).SessionId -ne 0) {
  $since = Get-Date
  tsdiscon (Get-Process -Id $PID).SessionId 2>&1 | Out-Null
  Start-Sleep 5
  Say 'disconnected: sessions' (query session 2>&1 | Out-String).Trim()
  Say 'disconnected: set up' (App 'set-up')
  Say 'disconnected: task' (StateOf $label)
  Say 'disconnected: events' (Ids $label $since)
  Remove $label
}
Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $from } -ErrorAction SilentlyContinue | Sort-Object TimeCreated | ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id) $(($_.Message -split "`n")[0].Trim())" } | Out-File "$ev\events.txt"
exit 0
