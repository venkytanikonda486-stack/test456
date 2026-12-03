param (
    [Parameter(Mandatory=$true)]
    [string]$TenantId,

    [Parameter(Mandatory=$true)]
    [string]$ClientId,

    [Parameter(Mandatory=$true)]
    [string]$ClientSecret,

    [Parameter(Mandatory=$true)]
    [string]$WorkspaceId
)

$ErrorActionPreference = "Stop"

Write-Host "========================================="
Write-Host "PBIP Deployment to Microsoft Fabric"
Write-Host "========================================="

# Validate Workspace ID is provided
if ([string]::IsNullOrWhiteSpace($WorkspaceId)) {
    throw "WorkspaceId cannot be empty."
}

Write-Host "Target Workspace ID: $WorkspaceId"

# -------------------------------------------------------
# Download FabricPS-PBIP PowerShell module
# -------------------------------------------------------

$moduleFolder = Join-Path $PSScriptRoot "modules"

New-Item `
    -ItemType Directory `
    -Path $moduleFolder `
    -Force | Out-Null

$baseUrl = "https://raw.githubusercontent.com/microsoft/Analysis-Services/master/pbidevmode/fabricps-pbip"

$moduleFiles = @(
    "FabricPS-PBIP.psm1",
    "FabricPS-PBIP.psd1"
)

foreach ($file in $moduleFiles) {

    $url = "$baseUrl/$file"
    $destination = Join-Path $moduleFolder $file

    Write-Host "Downloading $file..."

    Invoke-WebRequest `
        -Uri $url `
        -OutFile $destination
}

# -------------------------------------------------------
# Load Fabric PBIP module
# -------------------------------------------------------

Import-Module `
    "$moduleFolder\FabricPS-PBIP.psd1" `
    -Force

Write-Host "Fabric PBIP module loaded."

# -------------------------------------------------------
# Service Principal authentication
# -------------------------------------------------------

$secureSecret = ConvertTo-SecureString `
    $ClientSecret `
    -AsPlainText `
    -Force

$credential = New-Object `
    System.Management.Automation.PSCredential(
        $ClientId,
        $secureSecret
    )

Write-Host "Authenticating service principal..."

Connect-AzAccount `
    -ServicePrincipal `
    -Tenant $TenantId `
    -Credential $credential `
    -WarningAction SilentlyContinue | Out-Null

Write-Host "Service principal authenticated."

# Initialize Fabric authentication using current Az context
Set-FabricAuthToken

Write-Host "Connected to Microsoft Fabric."

# -------------------------------------------------------
# Verify target workspace
# -------------------------------------------------------

Write-Host "Verifying target workspace..."

$workspace = Invoke-FabricAPIRequest `
    -Uri "workspaces/$WorkspaceId" `
    -Method GET

if (-not $workspace) {
    throw "Workspace ID '$WorkspaceId' could not be accessed."
}

Write-Host "Workspace found:"
Write-Host "Name: $($workspace.displayName)"
Write-Host "ID:   $($workspace.id)"

# -------------------------------------------------------
# Deploy Semantic Model
# -------------------------------------------------------

$semanticModels = Get-ChildItem `
    -Path $PSScriptRoot `
    -Directory `
    -Filter "*.SemanticModel"

if (-not $semanticModels) {
    throw "No .SemanticModel folder was found in the repository."
}

foreach ($semanticModel in $semanticModels) {

    Write-Host "========================================="
    Write-Host "Deploying Semantic Model:"
    Write-Host $semanticModel.Name
    Write-Host "========================================="

    Import-FabricItem `
        -workspaceId $WorkspaceId `
        -path $semanticModel.FullName
}

# -------------------------------------------------------
# Deploy Report
# -------------------------------------------------------

$reports = Get-ChildItem `
    -Path $PSScriptRoot `
    -Directory `
    -Filter "*.Report"

if (-not $reports) {
    throw "No .Report folder was found in the repository."
}

foreach ($report in $reports) {

    Write-Host "========================================="
    Write-Host "Deploying Report:"
    Write-Host $report.Name
    Write-Host "========================================="

    Import-FabricItem `
        -workspaceId $WorkspaceId `
        -path $report.FullName
}

Write-Host "========================================="
Write-Host "PBIP deployment completed successfully."
Write-Host "========================================="
