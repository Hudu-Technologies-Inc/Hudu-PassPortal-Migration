$workdir = $PSScriptRoot
if ($MyInvocation.InvocationName -eq '.') {
    Write-Host "Script was dot-sourced" -ForegroundColor Green
} else {
    Write-Host "Script was executed without dot-sourcing, this is the recommended method of running the script to ensure settings are retained in the session" -ForegroundColor Yellow; write-warning "exiting to prevent issues later on, please dot-source the script by running `. .\yourenvironmentfile.ps1` from powershell 7.5 or later (ideally as Administrator)" -ForegroundColor Red;
    exit 1
}
### CONFIGURATION
##
#
$AssociatePassowrdsAssets = $AssociatePassowrdsAssets ?? $false
$RunSummary = $null
$workdir = $workdir ?? $PSScriptRoot
foreach ($requiredfolder in @("$workdir\logs","$workdir\logs\errored","$workdir\tmp")) {
    if (-not (Test-Path $requiredfolder)) {
        New-Item -ItemType Directory -Path $requiredfolder -Force -ErrorAction Stop | Out-Null
    }
}
if ([string]::IsNullOrWhiteSpace($passportalData_APIkeyID)) {
    $passportalData_APIkeyID = Read-Host "Passportal API key / access key ID (legacy or sa_ service account)"
}
if ([string]::IsNullOrWhiteSpace($PassportalData_SecretKey)) {
    $PassportalData_SecretKey = Read-Host "Passportal API secret / secret access key" -MaskInput
}
$passportalData = @{
    docTypes = @("asset","active_directory","application","backup","email","folders","file_sharing","contact","location","internet","lan","printing","remote_access","vendor","virtualization","voice","wireless","licencing","custom","ssl");
    # Retain the existing property names: APIkey is the key ID; APIkeyId holds the secret.
    APIkey = $passportalData_APIkeyID; APIkeyId = $PassportalData_SecretKey
    OrganizationKey = $PassportalData_OrganizationKey
    AuthType = $PassportalAuthType ?? 'Auto'
    Token = $null; RefreshToken = $null; ExpiryTime = $null; Headers = @{}; BaseURL = $null; clients=@(); Documents =@(); csvData = @{}
}

$PassportalSkipDocTypes = @($PassportalSkipDocTypes)
if ($PassportalSkipDocTypes.Count -gt 0) {
    $passportalData.docTypes = @($passportalData.docTypes | Where-Object { $_ -notin $PassportalSkipDocTypes })
    Write-Host "Skipping Passportal doctypes: $($PassportalSkipDocTypes -join ', ')" -ForegroundColor DarkYellow
}

$PassportalDocsConvert = $PassportalDocsConvert ?? $false
$sensitiveVars = @("PassportalApiKey","PassportalApiKeyId","passportalData_APIkeyID","PassportalData_SecretKey","PassportalData_OrganizationKey","authResult","HuduApiKey","PassPortalHeaders","passportalData")
$HuduBaseURL = $HuduBaseURL ?? "$(read-host "please enter your Hudu Base url")"
$HuduAPIKey = $HuduAPIKey ?? "$(read-host "please enter your Hudu API Key")"
$SelectedLocation = $SelectedLocation ?? $(Select-ObjectFromList -allowNull $false -objects $PPBaseURIs -message "Choose your Location for Passportal API access")
$passportalData.BaseURL = "https://$($SelectedLocation.APIBase).passportalmsp.com/"
$PassportalDocsConvert = $PassportalDocsConvert ?? ([bool]$(Select-ObjectFromList -message "Do you have any Runbook PDF exports to parse/split into individual articles?" -objects @("Yes","No, I don't want to move any runbooks") -allowNull $true) -eq "Yes") ?? $false
if ($true -eq $PassportalDocsConvert){Write-Host "You are set to include Runbooks in this migration. $(if ($null -eq $PassportalRunbooksPath) {'We will ask you for a path for these later'} else {"Your Rubooks path is set to $PassportalRunbooksPath"})"}


$MatchedCompanies = @()
$CreatedCompanies = @()
$CreatedLayouts = @()
$CreatedAssets = @()
$CreatedPasswords = @()
$CreatedFolders = @()
$foundDocs = 0

### SETUP
##
#
foreach ($file in $(Get-ChildItem -Path ".\helpers" -Filter "*.ps1" -File | Sort-Object Name)) {
    Write-Host "Importing: $($file.Name)" -ForegroundColor DarkBlue; . $file.FullName;
}
Set-IncrementedState -newState "Set up and init"
Set-PrintAndLog -message "using $($selectedLocation.name) / $BaseUri for PassPortal" -Color DarkBlue
Set-Content -Path $logFile -Value "Starting Passportal Migration" 
Set-PrintAndLog -message "Checked Powershell Version... $(Get-PSVersionCompatible)" -Color DarkBlue
Set-HuduModuleInitialized -HuduBaseURL $HuduBaseURL -HuduAPIKey $HuduAPIKey
$currentVersionResult = $($currentVersionResult ?? $([version]((get-huduappinfo).version))); $MinAllowedVersion = ([version]"2.44.0"); $DisallowedVersions = @([version]("2.37.0")); if ($currentVersionResult -lt $MinAllowedVersion){Write-Host "Sorry, your Hudu version $currentVersionResult is not supported. You'll need to upgrade to $($MinAllowedVersion) in order to continue."; exit 1;}; if ($DisallowedVersions -contains [version]($currentVersionResult)) {write-host "disallowed version $($currentVersionResult); Please upgrade or downgrade if possible first." -ForegroundColor Red; exit 1;};
try {$migrationRecord = Set-MigrationRecord} catch {}
Set-PrintAndLog -message "Imported Hudu Module.." -Color DarkBlue
Set-IncrementedState -newState "Check Source data and get Source Data Options"

### LOAD SOURCEDATA
##
#
Set-IncrementedState -newState "Authenticate to Passportal"
$authResult = Get-PassportalAuthToken    
$passportalData.Token = $authResult.token
$passportalData.RefreshToken = $authResult.refresh_token
$passportalData.ExpiryTime = $authResult.expiry_time
$passportalData.Headers = $authResult.headers

Set-IncrementedState -newState "Load Source Data"
. .\jobs\load-sourcedata.ps1

### LOAD DESTDATA and determine import strategy
##
#
Set-IncrementedState -newState "Obtain data from Hudu Instance- $(Get-HuduBaseURL)"
. .\jobs\load-destinationdata.ps1

### Transfer assets, companies, and layouts into hudu
##
#
Set-IncrementedState -newState "Transfer assets, companies, and layouts into hudu"
. .\jobs\transfer-companies-assets-layouts.ps1

Set-IncrementedState -newState "Set Layouts as active"
foreach ($layout in Get-HuduAssetLayouts) {Set-PrintAndLog -message "setting $($(Set-HuduAssetLayout -id $layout.id -Active $true).asset_layout.name) as active" -Color DarkMagenta }


### Transfer passwords if CSVs present
##
#
Set-IncrementedState -newState "Import and match passwords from CSV data"
. .\jobs\transfer-passwords.ps1

### Optional Runbooks PDF split/parse
##
#
if ($true -eq $PassportalDocsConvert){
    Set-IncrementedState -newState "Optional Runbooks PDF split and parse to articles"
    . .\jobs\convert-runbooks-to-articles.ps1
}

Set-IncrementedState -newState "Wrap-Up"
. .\jobs\wrap-up.ps1

Set-IncrementedState -newState "Calculate and Relay Results"
. .\jobs\relay-results.ps1


Set-IncrementedState -newState "Complete"


# Set-IncrementedState -newState "Import and match websites from SSL data"
Set-IncrementedState -newState "Wrap-Up, and Unsetting $($sensitiveVars.count) sensitive vars"
foreach ($var in $sensitiveVars) {
    Set-PrintAndLog -message  "Unset Sensitive Var $var"
    Unset-Vars -varname $var
}
