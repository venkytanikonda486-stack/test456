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
    [string]$ConnectivityType = "OnPremisesDataGateway"
)

$ErrorActionPreference = "Stop"

Write-Host "========================================="
Write-Host "PBIP Deployment to Microsoft Fabric"
Write-Host "========================================="

# =======================================================
# Validate parameters
# =======================================================

if ([string]::IsNullOrWhiteSpace($TenantId)) {
    throw "TenantId cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($ClientId)) {
    throw "ClientId cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($ClientSecret)) {
    throw "ClientSecret cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($WorkspaceId)) {
    throw "WorkspaceId cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($ConnectionId)) {
    throw "ConnectionId cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($DataSourceType)) {
    throw "DataSourceType cannot be empty."
}

if ([string]::IsNullOrWhiteSpace($DataSourcePath)) {
    throw "DataSourcePath cannot be empty."
}

Write-Host "Target Workspace ID: $WorkspaceId"
Write-Host "Data Source Type: $DataSourceType"
Write-Host "Connectivity Type: $ConnectivityType"


# =======================================================
# Create module directory
# =======================================================

$moduleFolder = Join-Path $PSScriptRoot "modules"

New-Item `
    -ItemType Directory `
    -Path $moduleFolder `
    -Force | Out-Null


# =======================================================
# Download FabricPS-PBIP module
# =======================================================

$baseUrl = "https://raw.githubusercontent.com/microsoft/Analysis-Services/master/pbidevmode/fabricps-pbip"

$moduleFiles = @(
    "FabricPS-PBIP.psm1",
    "FabricPS-PBIP.psd1"
)

foreach ($file in $moduleFiles) {

    Write-Host "Downloading $file..."

    $downloadUrl = "$baseUrl/$file"
    $destination = Join-Path $moduleFolder $file

    Invoke-WebRequest `
        -Uri $downloadUrl `
        -OutFile $destination
}


# =======================================================
# Import FabricPS-PBIP module
# =======================================================

Import-Module `
    "$moduleFolder\FabricPS-PBIP.psd1" `
    -Force

Write-Host "Fabric PBIP module loaded."


# =======================================================
# Validate Fabric functions
# =======================================================

$requiredCommands = @(
    "Import-FabricItem",
    "Invoke-FabricAPIRequest",
    "Set-FabricAuthToken"
)

foreach ($command in $requiredCommands) {

    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "$command was not loaded from FabricPS-PBIP."
    }
}

Write-Host "Fabric deployment functions are available."


# =======================================================
# Create Service Principal credential
# =======================================================

$secureSecret = ConvertTo-SecureString `
    $ClientSecret `
    -AsPlainText `
    -Force

$credential = New-Object `
    System.Management.Automation.PSCredential(
        $ClientId,
        $secureSecret
    )


# =======================================================
# Authenticate Service Principal
# =======================================================

Write-Host ""
Write-Host "Authenticating service principal..."

Connect-AzAccount `
    -ServicePrincipal `
    -Tenant $TenantId `
    -Credential $credential `
    -WarningAction SilentlyContinue | Out-Null

Write-Host "Service principal authenticated."


# =======================================================
# Initialize Fabric authentication
# =======================================================

Set-FabricAuthToken

Write-Host "Connected to Microsoft Fabric."


# =======================================================
# Verify workspace
# =======================================================

Write-Host ""
Write-Host "Verifying target workspace..."

$workspace = Invoke-FabricAPIRequest `
    -Uri "workspaces/$WorkspaceId" `
    -Method GET

if (-not $workspace) {
    throw "Workspace '$WorkspaceId' could not be accessed."
}

Write-Host "Workspace found:"
Write-Host "Name: $($workspace.displayName)"
Write-Host "ID:   $($workspace.id)"


# =======================================================
# Discover Semantic Models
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

foreach ($model in $semanticModels) {
    Write-Host " - $($model.Name)"
}


# =======================================================
# Deployment results
# =======================================================

$deploymentResults = @()


# =======================================================
# Deploy each Semantic Model and matching Report
# =======================================================

foreach ($semanticModel in $semanticModels) {

    $projectName = $semanticModel.Name -replace '\.SemanticModel$', ''

    $semanticModelPath = $semanticModel.FullName

    $reportFolderName = "$projectName.Report"

    $reportPath = Join-Path `
        $PSScriptRoot `
        $reportFolderName

    Write-Host ""
    Write-Host "========================================="
    Write-Host "Processing PBIP project:"
    Write-Host $projectName
    Write-Host "========================================="


    # ===================================================
    # Validate Semantic Model definition
    # ===================================================

    $pbismFile = Get-ChildItem `
        -LiteralPath $semanticModelPath `
        -Filter "*.pbism" `
        -File `
        -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if (-not $pbismFile) {
        throw "No .pbism file found for '$projectName'."
    }


    # ===================================================
    # Deploy Semantic Model
    # ===================================================

    Write-Host ""
    Write-Host "Deploying Semantic Model:"
    Write-Host $semanticModel.Name

    $semanticModelResult = Import-FabricItem `
        -workspaceId $WorkspaceId `
        -path $semanticModelPath

    if (-not $semanticModelResult) {
        throw "Semantic Model deployment failed for '$projectName'."
    }

    $semanticModelId = $semanticModelResult.id

    if ([string]::IsNullOrWhiteSpace($semanticModelId)) {
        throw "Unable to determine Semantic Model ID for '$projectName'."
    }

    Write-Host ""
    Write-Host "Semantic Model deployment successful."
    Write-Host "Semantic Model ID: $semanticModelId"


    # ===================================================
    # Bind Fabric connection to Semantic Model
    # ===================================================

    Write-Host ""
    Write-Host "========================================="
    Write-Host "Binding Data Source Connection"
    Write-Host "========================================="

    Write-Host "Semantic Model: $projectName"
    Write-Host "Semantic Model ID: $semanticModelId"
    Write-Host "Connection ID: $ConnectionId"
    Write-Host "Data Source Type: $DataSourceType"
    Write-Host "Data Source Path: $DataSourcePath"
    Write-Host "Connectivity Type: $ConnectivityType"

    $connectionBinding = @{
        connectionBinding = @{
            id = $ConnectionId
            connectivityType = $ConnectivityType
            connectionDetails = @{
                type = $DataSourceType
                path = $DataSourcePath
            }
        }
    }

    $bindingBody = $connectionBinding |
        ConvertTo-Json -Depth 10

    Write-Host "Calling Semantic Model bindConnection API..."

    $bindingResult = Invoke-FabricAPIRequest `
        -Uri "workspaces/$WorkspaceId/semanticModels/$semanticModelId/bindConnection" `
        -Method POST `
        -Body $bindingBody

    Write-Host "Data source connection bound successfully."
    Write-Host "Semantic Model ID: $semanticModelId"
    Write-Host "Connection ID: $ConnectionId"


    # ===================================================
    # Check matching Report
    # ===================================================

    if (-not (Test-Path -LiteralPath $reportPath)) {

        Write-Warning "Matching Report not found:"
        Write-Warning $reportFolderName

        $deploymentResults += [PSCustomObject]@{
            ProjectName      = $projectName
            SemanticModelId  = $semanticModelId
            ConnectionId     = $ConnectionId
            ReportId         = ""
            Status           = "Semantic Model deployed and connection bound - Report missing"
        }

        continue
    }


    # ===================================================
    # Validate Report definition
    # ===================================================

    $pbirFile = Get-ChildItem `
        -LiteralPath $reportPath `
        -Filter "*.pbir" `
        -File `
        -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if (-not $pbirFile) {
        throw "No .pbir file found for '$projectName'."
    }


    # ===================================================
    # Prepare Report to Semantic Model binding
    # ===================================================

    $reportProperties = @{
        semanticModelId = $semanticModelId
    }


    # ===================================================
    # Deploy Report
    # ===================================================

    Write-Host ""
    Write-Host "Deploying Report:"
    Write-Host $reportFolderName

    Write-Host "Binding Report to Semantic Model ID:"
    Write-Host $semanticModelId

    $reportResult = Import-FabricItem `
        -workspaceId $WorkspaceId `
        -path $reportPath `
        -itemProperties $reportProperties

    if (-not $reportResult) {
        throw "Report deployment failed for '$projectName'."
    }

    $reportId = $reportResult.id

    if ([string]::IsNullOrWhiteSpace($reportId)) {
        throw "Unable to determine Report ID for '$projectName'."
    }

    Write-Host ""
    Write-Host "Report deployment successful."
    Write-Host "Report ID: $reportId"


    # ===================================================
    # Save deployment result
    # ===================================================

    $deploymentResults += [PSCustomObject]@{
        ProjectName      = $projectName
        SemanticModelId  = $semanticModelId
        ConnectionId     = $ConnectionId
        ReportId         = $reportId
        Status           = "Success"
    }


    Write-Host ""
    Write-Host "Project completed successfully:"
    Write-Host $projectName
}


# =======================================================
# Deployment summary
# =======================================================

Write-Host ""
Write-Host "========================================="
Write-Host "PBIP DEPLOYMENT SUMMARY"
Write-Host "========================================="

Write-Host "Workspace:"
Write-Host $workspace.displayName

Write-Host ""

foreach ($result in $deploymentResults) {

    Write-Host "-----------------------------------------"
    Write-Host "Project: $($result.ProjectName)"
    Write-Host "Status: $($result.Status)"
    Write-Host "Semantic Model ID: $($result.SemanticModelId)"
    Write-Host "Connection ID: $($result.ConnectionId)"

    if (-not [string]::IsNullOrWhiteSpace($result.ReportId)) {
        Write-Host "Report ID: $($result.ReportId)"
    }
}

Write-Host ""
Write-Host "========================================="
Write-Host "ALL PBIP PROJECTS DEPLOYED SUCCESSFULLY"
Write-Host "========================================="
