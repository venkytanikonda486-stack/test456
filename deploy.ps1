param (
    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [string]$ClientId,

    [Parameter(Mandatory = $true)]
    [string]$ClientSecret,

    [Parameter(Mandatory = $true)]
    [string]$WorkspaceId,

    [Parameter(Mandatory = $true)]
    [string]$ConnectionId,

    [Parameter(Mandatory = $true)]
    [string]$DataSourceType,

    [Parameter(Mandatory = $true)]
    [string]$DataSourcePath,

    [Parameter(Mandatory = $false)]
    [string]$ConnectivityType = "ShareableCloud"
)

$ErrorActionPreference = "Stop"

Write-Host "========================================="
Write-Host "PBIP Deployment to Microsoft Fabric"
Write-Host "========================================="

# =======================================================
# Validate parameters
# =======================================================

$requiredValues = @{
    TenantId         = $TenantId
    ClientId         = $ClientId
    ClientSecret     = $ClientSecret
    WorkspaceId      = $WorkspaceId
    ConnectionId     = $ConnectionId
    DataSourceType   = $DataSourceType
    DataSourcePath   = $DataSourcePath
    ConnectivityType = $ConnectivityType
}

foreach ($entry in $requiredValues.GetEnumerator()) {
    if ([string]::IsNullOrWhiteSpace([string]$entry.Value)) {
        throw "$($entry.Key) cannot be empty."
    }
}

Write-Host "Workspace ID: $WorkspaceId"
Write-Host "Data Source Type: $DataSourceType"
Write-Host "Data Source Path: $DataSourcePath"
Write-Host "Connectivity Type: $ConnectivityType"

# Do not print ConnectionId because GitHub stores it as a secret.
Write-Host "Connection ID: AVAILABLE"

# =======================================================
# Download FabricPS-PBIP module
# =======================================================

$moduleFolder = Join-Path $PSScriptRoot "modules"

New-Item `
    -ItemType Directory `
    -Path $moduleFolder `
    -Force | Out-Null

$moduleBaseUrl = "https://raw.githubusercontent.com/microsoft/Analysis-Services/master/pbidevmode/fabricps-pbip"

$moduleFiles = @(
    "FabricPS-PBIP.psm1",
    "FabricPS-PBIP.psd1"
)

foreach ($moduleFile in $moduleFiles) {
    Write-Host "Downloading $moduleFile..."

    Invoke-WebRequest `
        -Uri "$moduleBaseUrl/$moduleFile" `
        -OutFile (Join-Path $moduleFolder $moduleFile)
}

# =======================================================
# Import FabricPS-PBIP module
# =======================================================

Import-Module `
    (Join-Path $moduleFolder "FabricPS-PBIP.psd1") `
    -Force

Write-Host "FabricPS-PBIP module loaded."

$requiredCommands = @(
    "Import-FabricItem",
    "Invoke-FabricAPIRequest",
    "Set-FabricAuthToken"
)

foreach ($commandName in $requiredCommands) {
    if (-not (Get-Command $commandName -ErrorAction SilentlyContinue)) {
        throw "$commandName was not loaded from FabricPS-PBIP."
    }
}

Write-Host "Fabric deployment functions are available."

# =======================================================
# Authenticate the service principal
# =======================================================

$secureSecret = ConvertTo-SecureString `
    $ClientSecret `
    -AsPlainText `
    -Force

$credential = [System.Management.Automation.PSCredential]::new(
    $ClientId,
    $secureSecret
)

Write-Host ""
Write-Host "Authenticating service principal..."

Connect-AzAccount `
    -ServicePrincipal `
    -Tenant $TenantId `
    -Credential $credential `
    -WarningAction SilentlyContinue | Out-Null

Write-Host "Service principal authenticated."

# Initialize token used by FabricPS-PBIP.
Set-FabricAuthToken

Write-Host "Connected to Microsoft Fabric."

# =======================================================
# Verify target workspace
# =======================================================

Write-Host ""
Write-Host "Verifying target workspace..."

$workspace = Invoke-FabricAPIRequest `
    -Uri "workspaces/$WorkspaceId" `
    -Method GET

if (-not $workspace) {
    throw "Workspace '$WorkspaceId' could not be accessed."
}

Write-Host "Workspace found."
Write-Host "Workspace Name: $($workspace.displayName)"
Write-Host "Workspace ID: $($workspace.id)"

# =======================================================
# Discover semantic models
# =======================================================

Write-Host ""
Write-Host "========================================="
Write-Host "Discovering PBIP projects"
Write-Host "========================================="

$semanticModels = @(
    Get-ChildItem `
        -Path $PSScriptRoot `
        -Directory `
        -Filter "*.SemanticModel"
)

if ($semanticModels.Count -eq 0) {
    throw "No .SemanticModel folders were found."
}

Write-Host "Semantic Models found: $($semanticModels.Count)"

foreach ($semanticModel in $semanticModels) {
    Write-Host " - $($semanticModel.Name)"
}

# =======================================================
# Deployment results
# =======================================================

$deploymentResults = @()
$bindingFailures = @()

# =======================================================
# Process every PBIP project
# =======================================================

foreach ($semanticModel in $semanticModels) {
    $projectName = $semanticModel.Name -replace '\.SemanticModel$', ''

    $semanticModelPath = $semanticModel.FullName
    $reportFolderName = "$projectName.Report"
    $reportPath = Join-Path $PSScriptRoot $reportFolderName

    Write-Host ""
    Write-Host "========================================="
    Write-Host "Processing PBIP project"
    Write-Host "Project: $projectName"
    Write-Host "========================================="

    # ===================================================
    # Validate semantic model definition
    # =======================================================

    $pbismFile = Get-ChildItem `
        -LiteralPath $semanticModelPath `
        -Filter "*.pbism" `
        -File `
        -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if (-not $pbismFile) {
        throw "No .pbism definition was found in '$($semanticModel.Name)'."
    }

    # ===================================================
    # Deploy/update semantic model
    # =======================================================

    Write-Host ""
    Write-Host "Deploying Semantic Model:"
    Write-Host $semanticModel.Name

    $semanticModelResult = Import-FabricItem `
        -WorkspaceId $WorkspaceId `
        -Path $semanticModelPath

    if (-not $semanticModelResult) {
        throw "Semantic Model deployment returned no result for '$projectName'."
    }

    $semanticModelId = [string]$semanticModelResult.id

    if ([string]::IsNullOrWhiteSpace($semanticModelId)) {
        throw "Unable to determine Semantic Model ID for '$projectName'."
    }

    Write-Host "Semantic Model deployment successful."
    Write-Host "Semantic Model ID: $semanticModelId"

    # ===================================================
    # Deploy/update matching report before connection bind
    # =======================================================

    $reportId = ""
    $reportStatus = "Report folder not found"

    if (Test-Path -LiteralPath $reportPath) {
        $pbirFile = Get-ChildItem `
            -LiteralPath $reportPath `
            -Filter "*.pbir" `
            -File `
            -ErrorAction SilentlyContinue |
            Select-Object -First 1

        if (-not $pbirFile) {
            throw "No .pbir definition was found in '$reportFolderName'."
        }

        Write-Host ""
        Write-Host "Deploying Report:"
        Write-Host $reportFolderName
        Write-Host "Binding Report to Semantic Model ID:"
        Write-Host $semanticModelId

        $reportProperties = @{
            semanticModelId = $semanticModelId
        }

        $reportResult = Import-FabricItem `
            -WorkspaceId $WorkspaceId `
            -Path $reportPath `
            -ItemProperties $reportProperties

        if (-not $reportResult) {
            throw "Report deployment returned no result for '$projectName'."
        }

        $reportId = [string]$reportResult.id

        if ([string]::IsNullOrWhiteSpace($reportId)) {
            throw "Unable to determine Report ID for '$projectName'."
        }

        $reportStatus = "Deployed"
        Write-Host "Report deployment successfulsful."
        Write-Host "Report ID: $reportId"
    }
    else {
        Write-Warning "Matching Report folder was not found: $reportFolderName"
    }

    # ===================================================
    # Validate Fabric connection
    # =======================================================

    Write-Host ""
    Write-Host "========================================="
    Write-Host "Validating Fabric Connection"
    Write-Host "========================================="

    $fabricConnection = $null

    try {
        $fabricConnection = Invoke-FabricAPIRequest `
            -Uri "connections/$ConnectionId" `
            -Method GET
    }
    catch {
        $connectionError = "Fabric connection could not be found or the service principal does not have access. Verify FABRIC_CONNECTION_ID and the connection permissions."

        Write-Error $connectionError

        $bindingFailures += [stomObject]@{
            ProjectName     = $projectName
            SemanticModelId = $semanticModelId
            Error           = $connectionError
        }

        $deploymentResults += [PSCustomObject]@{
            ProjectName      = $projectName
            SemanticModelId  = $semanticModelId
            ReportId         = $reportId
            ReportStatus     = $reportStatus
            ConnectionStatus = "Failed: connection not found or inaccessible"
        }

        continue
    }

    if (-not $fabricConnection) {
        $connectionError = "Fabric connection '$ConnectionId' was not returned by Fabric."

        Write-Error $connectionError

        $bindingFailures += [PSCustomObject]@{
            ProjectName     = $projectName
            SemanticModelId = $semanticModelId
            Error           = $connectionError
        }

        $deploymentResults += [PSCustomObject]@{
            ProjectName      = $projectName
            SemanticModelId  = $semanticModelId
            ReportId         = $reportId
            ReportStatus     = $reportStatus
            ConnectionStatus = "Failed: connection was not returned"
        }

        continue
    }

    Write-Host "Fabric Connection found."
    Write-Host "Connection Name: $($fabricConnection.displayName)"
    Write-Host "Connectivity Type: $($fabricConnection.connectivityType)"

    # ===================================================
    # Bind OData connection to semantic model
    # =======================================================

    Write-Host ""
    Write-Host "========================================="
    Write-Host "Binding Data Source Connection"
    Write-Host "========================================="

    Write-Host "Semantic Model: $projectName"
    Write-Host "Semantic Model ID: $semanticModelId"
    Write-Host "Connection ID: AVAILABLE"
    Write-Host "Data Source Type: $DataSourceType"
    Write-Host "Data Source Path: $DataSourcePath"
    Write-Host "Connectivity Type: $ConnectivityType"

    $bindingPayload = @{
        connectionBinding = @{
            id = $ConnectionId
            connectivityType = $ConnectivityType
            connectionDetails = @{
                type = $DataSourceType
                path = $DataSourcePath
            }
        }
    } | ConvertTo-Json -Depth 10

    $bindingStatus = "Not attempted"

    try {
        Invoke-FabricAPIRequest `
            -Uri "workspaces/$WorkspaceId/semanticModels/$semanticModelId/bindConnection" `
            -Method POST `
            -Body $bindingPayload | Out-Null

        $bindingStatus = "Bound successfully"
        Write-Host "Data-source connection binding completed successfully."
    }
    catch {
        $bindingStatus = "Failed: $($_.Exception.Message)"

        Write-Error "Connection binding failed for '$projectName'."
        Write-Error $_

        $bindingFailures += [PSCustomObject]@{
            ProjectName     = $projectName
            SemanticModelId = $semanticModelId
            Error           = $_.Exception.Message
        }
    }

    # ===================================================
    # Save project result
    # =======================================================

    $deploymentResults += [PSCustomObject]@{
        ProjectName      = $projectName
        SemanticModelId  = $semanticModelId
        ReportId         = $reportId
        ReportStatus     = $reportStatus
        ConnectionStatus = $bindingStatus
    }

    Write-Host ""
    Write-Host "Finished processing project: $projectName"
}

# =======================================================
# Deployment summary
# =======================================================

Write-Host ""
Write-Host "========================================="
Write-Host "PBIP DEPLOYMENT SUMMARY"
Write-Host "========================================="

Write-Host "Workspace: $($workspace.displayName)"
Write-Host "Workspace ID: $WorkspaceId"

foreach ($result in $deploymentResults) {
    Write-Host ""
    Write-Host "-----------------------------------------"
    Write-Host "Project: $($result.ProjectName)"
    Write-Host "Semantic Model ID: $($result.SemanticModelId)"
    Write-Host "Report Status: $($result.ReportStatus)"

    if (-not [string]::IsNullOrWhiteSpace($result.ReportId)) {
        Write-Host "Report ID: $($result.ReportId)"
    }

    Write-Host "Connection Status: $($result.ConnectionStatus)"
}

# Connection binding failures occur after semantic models and reports
# have been deployed. Fail the workflow at the end so the deployment
# remains visible while GitHub correctly reports the binding problem.

if ($bindingFailures.Count -gt 0) {
    Write-Host ""
    Write-Host "========================================="
    Write-Host "CONNECTION BINDING FAILURES"
    Write-Host "========================================="

    foreach ($failure in $bindingFailures) {
        Write-Host "Project: $($failure.ProjectName)"
        Write-Host "Semantic Model ID: $($failure.SemanticModelId)"
        Write-Host "Error: $($failure.Error)"
        Write-Host "-----------------------------------------"
    }

    throw "$($bindingFailures.Count) semantic model connection binding operation(s) failed. Semantic models and matching reports were still deployed."
}

Write-Host ""
Write-Host "========================================="
Write-Host "ALL PBIP PROJECTS DEPLOYED SUCCESSFULLY"
Write-Host "ALL CONNECTIONS BOUND SUCCESSFULLY"
Write-Host "========================================="
