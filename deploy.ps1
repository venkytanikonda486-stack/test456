param (
    [Parameter(Mandatory=$true)]
    [string]$TenantId,

    [Parameter(Mandatory=$true)]
    [string]$ClientId,

    [Parameter(Mandatory=$true)]
    [string]$ClientSecret,

    [Parameter(Mandatory=$true)]
    [string]$WorkspaceName
)

$ErrorActionPreference = "Stop"

Write-Host "========================================="
Write-Host "PBIP Deployment to Microsoft Fabric"
Write-Host "========================================="

# Create module directory
$moduleFolder = Join-Path $PSScriptRoot "modules"

New-Item `
    -ItemType Directory `
    -Path $moduleFolder `
    -Force | Out-Null

# Download Microsoft Fabric PBIP PowerShell helper module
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

# Import PBIP deployment module
Import-Module `
    "$moduleFolder\FabricPS-PBIP.psd1" `
    -Force

Write-Host "Fabric PBIP module loaded."

# Convert client secret
$secureSecret = ConvertTo-SecureString `
    $ClientSecret `
    -AsPlainText `
    -Force

# Create service principal credential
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

# Acquire Fabric API access token
$token = Get-AzAccessToken `
    -ResourceUrl "https://api.fabric.microsoft.com"

Set-FabricAuthToken `
    -token $token.Token

Write-Host "Connected to Microsoft Fabric."

# Find target workspace
$workspace = Invoke-FabricAPIRequest `
    -Uri "workspaces" `
    -Method GET

$targetWorkspace = $workspace.value |
    Where-Object {
        $_.displayName -eq $WorkspaceName
    }

if (-not $targetWorkspace) {
    throw "Workspace '$WorkspaceName' was not found."
}

$workspaceId = $targetWorkspace.id

Write-Host "Target Workspace:"
Write-Host $WorkspaceName
Write-Host "Workspace ID:"
Write-Host $workspaceId

# Find PBIP semantic models
$semanticModels = Get-ChildItem `
    -Path $PSScriptRoot `
    -Directory `
    -Filter "*.SemanticModel"

if (-not $semanticModels) {
    throw "No .SemanticModel folder was found."
}

foreach ($semanticModel in $semanticModels) {

    Write-Host "Deploying Semantic Model:"
    Write-Host $semanticModel.Name

    Import-FabricItem `
        -workspaceId $workspaceId `
        -path $semanticModel.FullName
}

# Find PBIP reports
$reports = Get-ChildItem `
    -Path $PSScriptRoot `
    -Directory `
    -Filter "*.Report"

if (-not $reports) {
    throw "No .Report folder was found."
}

foreach ($report in $reports) {

    Write-Host "Deploying Report:"
    Write-Host $report.Name

    Import-FabricItem `
        -workspaceId $workspaceId `
        -path $report.FullName
}

Write-Host "========================================="
Write-Host "PBIP deployment completed."
Write-Host "========================================="