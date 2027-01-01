$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$AirflowRoot = Join-Path $ProjectRoot "airflow"
Set-Location $ProjectRoot

$script:Results = @()
$script:TotalSteps = 0
$script:CurrentStep = 0
$script:Activity = ""
$script:DagRunId = $null

$script:LauncherStateRoot = Join-Path $env:TEMP "retail-lakehouse-ai-agent-launcher"
$script:StreamlitTerminalTitle = "Retail Lakehouse - Streamlit"
$script:DuckDbTerminalTitle = "Retail Lakehouse - DuckDB UI"
$script:StreamlitTerminalPidFile = Join-Path $script:LauncherStateRoot "streamlit-terminal.pid"
$script:DuckDbTerminalPidFile = Join-Path $script:LauncherStateRoot "duckdb-terminal.pid"
$script:ProjectBrowserMarker = "retail-lakehouse-ai-agent-browser-profile"
$script:ProjectBrowserProfileRoot = Join-Path $env:TEMP $script:ProjectBrowserMarker
$script:ProjectBrowserPidFile = Join-Path $script:LauncherStateRoot "project-browser.pid"

function Write-LauncherTitle {
    param([string]$Title)

    Write-Host ""
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host $Title -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
}

function Initialize-Progress {
    param(
        [string]$Activity,
        [int]$TotalSteps
    )

    $script:Activity = $Activity
    $script:TotalSteps = $TotalSteps
    $script:CurrentStep = 0
    $script:Results = @()

    Write-Progress -Activity $Activity -Status "Starting..." -PercentComplete 0
}

function Set-WaitingStatus {
    param([string]$Message)

    $percent = 0
    if ($script:TotalSteps -gt 0) {
        $percent = [math]::Floor((($script:CurrentStep - 1) / $script:TotalSteps) * 100)
    }
    if ($percent -lt 0) {
        $percent = 0
    }

    Write-Host "      $Message" -ForegroundColor DarkGray
    Write-Progress -Activity $script:Activity -Status $Message -PercentComplete $percent
}

function Invoke-LauncherStep {
    param(
        [string]$Name,
        [scriptblock]$Action
    )

    $script:CurrentStep++
    $stepNumber = $script:CurrentStep
    $percentBefore = [math]::Floor((($stepNumber - 1) / $script:TotalSteps) * 100)

    Write-Host ""
    Write-Host "[$stepNumber/$script:TotalSteps] [RUNNING] $Name" -ForegroundColor Yellow
    Write-Progress -Activity $script:Activity -Status $Name -PercentComplete $percentBefore

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        & $Action
        $stopwatch.Stop()

        $seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
        $script:Results += [pscustomobject]@{
            Step = "$stepNumber/$script:TotalSteps"
            Name = $Name
            Status = "SUCCESS"
            Seconds = $seconds
        }

        $percentAfter = [math]::Floor(($stepNumber / $script:TotalSteps) * 100)
        Write-Host "[$stepNumber/$script:TotalSteps] [SUCCESS] $Name - $seconds sec" -ForegroundColor Green
        Write-Progress -Activity $script:Activity -Status "$Name completed" -PercentComplete $percentAfter
    }
    catch {
        $stopwatch.Stop()

        $seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
        $script:Results += [pscustomobject]@{
            Step = "$stepNumber/$script:TotalSteps"
            Name = $Name
            Status = "FAILED"
            Seconds = $seconds
        }

        Write-Host "[$stepNumber/$script:TotalSteps] [FAILED] $Name - $seconds sec" -ForegroundColor Red
        Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

function Show-ProgressSummary {
    param([string]$Title)

    Write-Progress -Activity $script:Activity -Completed

    Write-Host ""
    Write-Host $Title -ForegroundColor Cyan
    $script:Results | Format-Table -AutoSize

    $totalSeconds = ($script:Results | Measure-Object -Property Seconds -Sum).Sum
    Write-Host "Total time: $totalSeconds sec" -ForegroundColor Cyan
}

function Wait-Until {
    param(
        [string]$Description,
        [int]$TimeoutSeconds,
        [scriptblock]$Condition
    )

    $elapsed = 0

    while ($elapsed -le $TimeoutSeconds) {
        if (& $Condition) {
            return
        }

        Set-WaitingStatus "$Description waiting... $elapsed/$TimeoutSeconds sec"
        Start-Sleep -Seconds 5
        $elapsed += 5
    }

    throw "$Description timed out after $TimeoutSeconds seconds."
}

function Invoke-NativeCommand {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory = $ProjectRoot
    )

    Push-Location $WorkingDirectory
    try {
        & $FilePath @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "$FilePath $($Arguments -join ' ') failed with exit code $LASTEXITCODE."
        }
    }
    finally {
        Pop-Location
    }
}

function Test-DockerEngine {
    try {
        & docker ps --format "{{.ID}}" 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    catch {
        return $false
    }
}

function Start-DockerDesktopIfNeeded {
    if (Test-DockerEngine) {
        Write-Host "      Docker engine already running." -ForegroundColor DarkGray
        return
    }

    $dockerDesktopPath = "C:\Program Files\Docker\Docker\Docker Desktop.exe"
    if (-not (Test-Path $dockerDesktopPath)) {
        throw "Docker Desktop not found at $dockerDesktopPath"
    }

    Write-Host "      Starting Docker Desktop..." -ForegroundColor DarkGray
    Start-Process $dockerDesktopPath

    Wait-Until "Docker engine" 180 {
        Test-DockerEngine
    }
}

function Get-ContainerHealth {
    param([string]$ContainerName)

    $status = & docker inspect --format "{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}" $ContainerName 2>$null

    if ($LASTEXITCODE -ne 0) {
        return "missing"
    }

    return (($status | Select-Object -First 1).ToString().Trim())
}

function Wait-ContainerHealthy {
    param(
        [string]$ContainerName,
        [int]$TimeoutSeconds = 180
    )

    $condition = {
        (Get-ContainerHealth $ContainerName) -eq "healthy"
    }.GetNewClosure()

    Wait-Until "$ContainerName healthy" $TimeoutSeconds $condition
}

function Test-HttpOk {
    param([string]$Url)

    try {
        $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5
        return ($response.StatusCode -ge 200 -and $response.StatusCode -lt 500)
    }
    catch {
        return $false
    }
}

function Test-PortListening {
    param([int]$Port)

    $connection = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue |
        Select-Object -First 1

    return ($null -ne $connection)
}

function Invoke-AirflowCliCapture {
    param([string[]]$Arguments)

    $dockerArgs = @("compose", "exec", "-T", "airflow-scheduler", "airflow") + $Arguments

    Push-Location $AirflowRoot
    $previousErrorActionPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"
        $output = & docker @dockerArgs 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
        Pop-Location
    }

    $cleanOutput = @(
        $output |
            Where-Object { $null -ne $_ } |
            ForEach-Object { $_.ToString() } |
            Where-Object {
                $_ -notmatch "FERNET_KEY" -or $_ -notmatch "not set"
            }
    )

    if ($exitCode -ne 0) {
        throw "Airflow CLI failed: airflow $($Arguments -join ' ')`n$($cleanOutput -join "`n")"
    }

    return ($cleanOutput -join "`n")
}

function Stop-ProcessOnPort {
    param(
        [int]$Port,
        [string]$Name
    )

    $connections = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue

    if (-not $connections) {
        Write-Host "      $Name is not running on port $Port." -ForegroundColor DarkGray
        return
    }

    $processIds = $connections | Select-Object -ExpandProperty OwningProcess -Unique

    foreach ($processId in $processIds) {
        if ($processId -gt 0) {
            Write-Host "      Stopping $Name process PID $processId on port $Port..." -ForegroundColor DarkGray
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
        }
    }
}

function Stop-DuckDbUiProcess {
    $processes = Get-CimInstance Win32_Process -Filter "Name = 'duckdb.exe'" |
        Where-Object {
            ($_.CommandLine -like "*-ui*" -or $_.CommandLine -like "*start_ui_server*") -and
            $_.CommandLine -like "*dev.duckdb*"
        }

    if (-not $processes) {
        Write-Host "      DuckDB UI process is not running." -ForegroundColor DarkGray
        return
    }

    foreach ($process in $processes) {
        Write-Host "      Stopping DuckDB UI process PID $($process.ProcessId)..." -ForegroundColor DarkGray
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

function Save-LauncherPid {
    param(
        [string]$PidFile,
        [int]$ProcessId
    )

    if (-not (Test-Path $script:LauncherStateRoot)) {
        New-Item -ItemType Directory -Force $script:LauncherStateRoot | Out-Null
    }

    Set-Content -LiteralPath $PidFile -Value $ProcessId -Encoding ASCII
}

function Close-LauncherTerminal {
    param(
        [string]$Name,
        [string]$PidFile,
        [string]$Title
    )

    $candidateIds = @()

    if (Test-Path $PidFile) {
        $savedPidText = Get-Content -LiteralPath $PidFile -ErrorAction SilentlyContinue |
            Select-Object -First 1

        $savedPid = 0
        if ([int]::TryParse([string]$savedPidText, [ref]$savedPid)) {
            $candidateIds += $savedPid
        }
    }

    $matchingProcesses = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" |
        Where-Object {
            $_.ProcessId -ne $PID -and $_.CommandLine -like "*$Title*"
        }

    if ($matchingProcesses) {
        $candidateIds += @($matchingProcesses | Select-Object -ExpandProperty ProcessId)
    }

    $candidateIds = @(
        $candidateIds |
            Where-Object { $_ -gt 0 -and $_ -ne $PID } |
            Select-Object -Unique
    )

    if (-not $candidateIds) {
        Write-Host "      $Name terminal is not running." -ForegroundColor DarkGray
        Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
        return
    }

    foreach ($candidateId in $candidateIds) {
        $process = Get-CimInstance Win32_Process -Filter "ProcessId = $candidateId" |
            Select-Object -First 1

        if (-not $process) {
            continue
        }

        if ($process.Name -notin @("powershell.exe", "pwsh.exe")) {
            continue
        }

        if ($process.CommandLine -notlike "*$Title*") {
            continue
        }

        Write-Host "      Closing $Name terminal PID $candidateId..." -ForegroundColor DarkGray
        Stop-Process -Id $candidateId -Force -ErrorAction SilentlyContinue
    }

    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
}

function Get-ProjectBrowserExe {
    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    return $null
}

function Open-ProjectBrowserPage {
    param(
        [string]$Name,
        [string]$Url
    )

    $browserExe = Get-ProjectBrowserExe

    if (-not $browserExe) {
        Write-Host "      Dedicated browser not found. Opening $Name in default browser." -ForegroundColor Yellow
        Write-Host "      Browser auto-close will not work for this page." -ForegroundColor Yellow
        Start-Process $Url
        return
    }

    if (-not (Test-Path $script:LauncherStateRoot)) {
        New-Item -ItemType Directory -Force $script:LauncherStateRoot | Out-Null
    }

    if (-not (Test-Path $script:ProjectBrowserProfileRoot)) {
        New-Item -ItemType Directory -Force $script:ProjectBrowserProfileRoot | Out-Null
    }

    $arguments = @(
        "`"--user-data-dir=$script:ProjectBrowserProfileRoot`"",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-session-crashed-bubble",
        "--new-window",
        $Url
    )

    Write-Host "      Opening $Name in dedicated project browser window..." -ForegroundColor DarkGray
    $browserProcess = Start-Process -FilePath $browserExe -ArgumentList $arguments -PassThru
    Save-LauncherPid $script:ProjectBrowserPidFile $browserProcess.Id
}

function Close-ProjectBrowserWindow {
    $candidateIds = @()

    if (Test-Path $script:ProjectBrowserPidFile) {
        $savedPidText = Get-Content -LiteralPath $script:ProjectBrowserPidFile -ErrorAction SilentlyContinue |
            Select-Object -First 1

        $savedPid = 0
        if ([int]::TryParse([string]$savedPidText, [ref]$savedPid)) {
            $candidateIds += $savedPid
        }
    }

    $matchingProcesses = Get-CimInstance Win32_Process -Filter "Name = 'msedge.exe' OR Name = 'chrome.exe'" |
        Where-Object {
            $_.CommandLine -like "*$script:ProjectBrowserMarker*" -and
            $_.CommandLine -notlike "*--type=*"
        }

    if ($matchingProcesses) {
        $candidateIds += @($matchingProcesses | Select-Object -ExpandProperty ProcessId)
    }

    $candidateIds = @(
        $candidateIds |
            Where-Object { $_ -gt 0 } |
            Select-Object -Unique
    )

    if (-not $candidateIds) {
        Write-Host "      Streamlit and DuckDB browser window is not running." -ForegroundColor DarkGray
        Remove-Item -LiteralPath $script:ProjectBrowserPidFile -Force -ErrorAction SilentlyContinue
        return
    }

    foreach ($candidateId in $candidateIds) {
        $process = Get-CimInstance Win32_Process -Filter "ProcessId = $candidateId" |
            Select-Object -First 1

        if (-not $process) {
            continue
        }

        if ($process.Name -notin @("msedge.exe", "chrome.exe")) {
            continue
        }

        if ($process.CommandLine -notlike "*$script:ProjectBrowserMarker*") {
            continue
        }

        if ($process.CommandLine -like "*--type=*") {
            continue
        }

        Write-Host "      Closing Streamlit and DuckDB browser window PID $candidateId..." -ForegroundColor DarkGray

        $browserProcess = Get-Process -Id $candidateId -ErrorAction SilentlyContinue
        if ($browserProcess -and $browserProcess.MainWindowHandle -ne 0) {
            $browserProcess.CloseMainWindow() | Out-Null
            Start-Sleep -Seconds 2
        }

        $stillRunning = Get-Process -Id $candidateId -ErrorAction SilentlyContinue
        if ($stillRunning) {
            Stop-Process -Id $candidateId -Force -ErrorAction SilentlyContinue
        }
    }

    Remove-Item -LiteralPath $script:ProjectBrowserPidFile -Force -ErrorAction SilentlyContinue
}

function Start-StreamlitWindow {
    if (Test-PortListening 8501) {
        Write-Host "      Streamlit already running on port 8501." -ForegroundColor DarkGray
        return
    }

    $command = "`$host.UI.RawUI.WindowTitle = '$script:StreamlitTerminalTitle'; Set-Location -LiteralPath '$ProjectRoot'; uv run streamlit run app.py"
    $terminalProcess = Start-Process powershell.exe -ArgumentList @("-NoExit", "-Command", $command) -PassThru
    Save-LauncherPid $script:StreamlitTerminalPidFile $terminalProcess.Id
}

function Start-Project {
    Write-LauncherTitle "START PROJECT"
    Initialize-Progress "Starting Retail Lakehouse Project" 9
    $script:DagRunId = $null

    try {
        Invoke-LauncherStep "Check Docker Desktop engine" {
            Start-DockerDesktopIfNeeded
        }

        Invoke-LauncherStep "Start PostgreSQL and RustFS" {
            Invoke-NativeCommand "docker" @("compose", "up", "-d") $ProjectRoot
        }

        Invoke-LauncherStep "Wait for PostgreSQL and RustFS ready" {
            Wait-ContainerHealthy "retail-lakehouse-ai-agent-postgres-1" 180

            Wait-Until "RustFS console" 120 {
                Test-HttpOk "http://localhost:9001"
            }
        }

        Invoke-LauncherStep "Run Bronze incremental load" {
            Invoke-NativeCommand "uv" @("run", "python", "src/retail_lakehouse/ingestion/postgres_to_bronze.py") $ProjectRoot
        }

        Invoke-LauncherStep "Start Airflow services" {
            Invoke-NativeCommand "docker" @("compose", "up", "-d") $AirflowRoot
        }

        Invoke-LauncherStep "Wait for Airflow healthy" {
            Wait-ContainerHealthy "airflow-airflow-apiserver-1" 240
            Wait-ContainerHealthy "airflow-airflow-scheduler-1" 240
        }

        Invoke-LauncherStep "Unpause and trigger orchestrate DAG" {
            $unpauseOutput = Invoke-AirflowCliCapture @("dags", "unpause", "orchestrate")
            Write-Host $unpauseOutput

            $triggerOutput = Invoke-AirflowCliCapture @("dags", "trigger", "orchestrate")
            Write-Host $triggerOutput

            if ($triggerOutput -match "(manual__[A-Za-z0-9_:\-\.\+]+)") {
                $script:DagRunId = $Matches[1]
            }
            else {
                throw "Could not find DAG run id in trigger output."
            }

            Write-Host "      DAG run id: $script:DagRunId" -ForegroundColor DarkGray
        }

        Invoke-LauncherStep "Wait for DAG completion" {
            Wait-Until "DAG completion" 900 {
                $stateOutput = Invoke-AirflowCliCapture @("dags", "state", "orchestrate", $script:DagRunId)
                Write-Host "      DAG state output: $($stateOutput.Trim())" -ForegroundColor DarkGray

                if ($stateOutput -match "failed") {
                    throw "DAG run failed. Check Airflow UI logs."
                }

                return ($stateOutput -match "success")
            }
        }

        Invoke-LauncherStep "Start Streamlit and open browser" {
            Start-StreamlitWindow

            Wait-Until "Streamlit" 120 {
                Test-HttpOk "http://localhost:8501"
            }

            Open-ProjectBrowserPage "Streamlit UI" "http://localhost:8501"
            Start-Process "http://localhost:8080"
        }

        Show-ProgressSummary "START COMPLETED"
        Write-Host ""
        Write-Host "Manual next step: Write prompt in Streamlit and verify answer." -ForegroundColor Green
    }
    catch {
        Show-ProgressSummary "START FAILED"
        Write-Host ""
        Write-Host "Start stopped because one step failed. Fix error and run Start again." -ForegroundColor Red
    }
}

function Stop-Project {
    Write-LauncherTitle "STOP PROJECT"
    Initialize-Progress "Stopping Retail Lakehouse Project" 7

    try {
        Invoke-LauncherStep "Stop Streamlit" {
            Stop-ProcessOnPort 8501 "Streamlit"

            Wait-Until "Streamlit port closed" 30 {
                -not (Test-PortListening 8501)
            }
        }

        Invoke-LauncherStep "Stop DuckDB UI" {
            Stop-DuckDbUiProcess
            Start-Sleep -Seconds 2
        }

        Invoke-LauncherStep "Stop Airflow services" {
            if (Test-DockerEngine) {
                Invoke-NativeCommand "docker" @("compose", "down") $AirflowRoot
            }
            else {
                Write-Host "      Docker engine is not running. Skipping Airflow stop." -ForegroundColor DarkGray
            }
        }

        Invoke-LauncherStep "Stop PostgreSQL and RustFS" {
            if (Test-DockerEngine) {
                Invoke-NativeCommand "docker" @("compose", "down") $ProjectRoot
            }
            else {
                Write-Host "      Docker engine is not running. Skipping PostgreSQL and RustFS stop." -ForegroundColor DarkGray
            }
        }

        Invoke-LauncherStep "Verify project ports closed" {
            Wait-Until "Project ports closed" 60 {
                -not (Test-PortListening 8501) -and
                -not (Test-PortListening 8080) -and
                -not (Test-PortListening 5433) -and
                -not (Test-PortListening 9000) -and
                -not (Test-PortListening 9001)
            }
        }

        Invoke-LauncherStep "Close Streamlit and DuckDB terminals" {
            Close-LauncherTerminal "Streamlit" $script:StreamlitTerminalPidFile $script:StreamlitTerminalTitle
            Close-LauncherTerminal "DuckDB UI" $script:DuckDbTerminalPidFile $script:DuckDbTerminalTitle
            Start-Sleep -Seconds 1
        }

        Invoke-LauncherStep "Close Streamlit and DuckDB browser window" {
            Close-ProjectBrowserWindow
            Start-Sleep -Seconds 1
        }

        Show-ProgressSummary "STOP COMPLETED"
        Write-Host ""
        Write-Host "Project stopped. Docker volumes and data are preserved." -ForegroundColor Green
    }
    catch {
        Show-ProgressSummary "STOP FAILED"
        Write-Host ""
        Write-Host "Stop stopped because one step failed. Check error above." -ForegroundColor Red
    }
}

function Open-DuckDbUi {
    Write-LauncherTitle "OPEN DUCKDB UI"
    Initialize-Progress "Opening DuckDB UI" 2

    try {
        Invoke-LauncherStep "Check Streamlit lock warning" {
            if (Test-PortListening 8501) {
                Write-Host "      Warning: Streamlit is running." -ForegroundColor Yellow
                Write-Host "      DuckDB UI may lock dev.duckdb. Close DuckDB UI before asking Streamlit prompt." -ForegroundColor Yellow
            }
            else {
                Write-Host "      Streamlit is not running. DuckDB UI lock risk is low." -ForegroundColor DarkGray
            }
        }

        Invoke-LauncherStep "Open DuckDB UI window" {
            $existing = Get-CimInstance Win32_Process -Filter "Name = 'duckdb.exe'" |
                Where-Object {
                    ($_.CommandLine -like "*-ui*" -or $_.CommandLine -like "*start_ui_server*") -and
                    $_.CommandLine -like "*dev.duckdb*"
                }

            if ($existing) {
                Write-Host "      DuckDB UI already running. Opening browser page." -ForegroundColor DarkGray
                Open-ProjectBrowserPage "DuckDB UI" "http://localhost:4213"
                return
            }

            $command = "`$host.UI.RawUI.WindowTitle = '$script:DuckDbTerminalTitle'; Set-Location -LiteralPath '$ProjectRoot'; duckdb -interactive -cmd 'LOAD ui; CALL start_ui_server();' dbt\retail_lakehouse\dev.duckdb"
            $terminalProcess = Start-Process powershell.exe -ArgumentList @("-NoExit", "-Command", $command) -PassThru
            Save-LauncherPid $script:DuckDbTerminalPidFile $terminalProcess.Id

            Wait-Until "DuckDB UI" 60 {
                Test-HttpOk "http://localhost:4213"
            }

            Open-ProjectBrowserPage "DuckDB UI" "http://localhost:4213"
        }

        Show-ProgressSummary "DUCKDB UI OPENED"
        Write-Host ""
        Write-Host "Manual next step: Verify SQL result in DuckDB UI, then close DuckDB UI before Streamlit prompt." -ForegroundColor Green
    }
    catch {
        Show-ProgressSummary "DUCKDB UI FAILED"
        Write-Host ""
        Write-Host "DuckDB UI opening failed. Check error above." -ForegroundColor Red
    }
}

function Wait-ForEnter {
    Write-Host ""
    Read-Host "Press Enter to return to menu" | Out-Null
}

function Start-LauncherMenu {
    while ($true) {
        Write-LauncherTitle "RETAIL LAKEHOUSE PROJECT LAUNCHER"

        Write-Host "1. Start Project" -ForegroundColor Green
        Write-Host "2. Stop Project" -ForegroundColor Red
        Write-Host "3. Open DuckDB UI" -ForegroundColor Yellow
        Write-Host "4. Exit" -ForegroundColor Cyan
        Write-Host ""

        $choice = Read-Host "Enter choice"

        switch ($choice) {
            "1" {
                Start-Project
                Wait-ForEnter
            }
            "2" {
                Stop-Project
                Wait-ForEnter
            }
            "3" {
                Open-DuckDbUi
                Wait-ForEnter
            }
            "4" {
                Write-Host ""
                Write-Host "Exiting launcher." -ForegroundColor Cyan
                return
            }
            default {
                Write-Host ""
                Write-Host "Invalid choice. Please enter 1, 2, 3, or 4." -ForegroundColor Red
                Wait-ForEnter
            }
        }
    }
}

Start-LauncherMenu