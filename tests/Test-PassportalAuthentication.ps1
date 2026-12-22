# Run with: pwsh -NoProfile -File ./tests/Test-PassportalAuthentication.ps1
# All HTTP requests and prompts are replaced with local test doubles.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../helpers/passportal.ps1')

# Exercise the driver's credential setup without running migration jobs or loading Hudu.
$parseTokens = $null
$parseErrors = $null
$driverAst = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot '../Passportal-Migration.ps1'), [ref]$parseTokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw 'The migration script has syntax errors.' }
$credentialSetup = [scriptblock]::Create((@($driverAst.EndBlock.Statements | Where-Object {
    ($_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq '$passportalData') -or
    ($_ -is [System.Management.Automation.Language.IfStatementAst] -and $_.Extent.Text -match '^if \(\[string\]::IsNullOrWhiteSpace\(\$(passportalData_APIkeyID|PassportalData_SecretKey)\)')
} | ForEach-Object { $_.Extent.Text }) -join "`n"))

function Invoke-RestMethod {
    param($Uri, $Method, $Headers, $Body, $ContentType, $ErrorAction)
    $script:requests += @{ Uri = $Uri; Method = $Method; Headers = $Headers; Body = $Body; ContentType = $ContentType; ErrorAction = $ErrorAction }
    if ($script:httpError) { throw $script:httpError }
    return $script:response
}

function Read-Host {
    param($Prompt, [switch]$MaskInput)
    $script:prompts += @{ Prompt = $Prompt; MaskInput = $MaskInput.IsPresent }
    return $script:promptValue
}

function Set-PrintAndLog {
    param($message, $Color)
    $script:messages += $message
}

function Assert-Equal {
    param($Actual, $Expected)
    if ($Actual -cne $Expected) { throw "Expected '$Expected', got '$Actual'." }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$MessagePattern)
    $caught = $null
    try { & $Action | Out-Null } catch { $caught = $_ }
    if ($null -eq $caught) { throw 'Expected an exception.' }
    if ($caught.Exception.Message -notlike $MessagePattern) { throw "Unexpected exception: $($caught.Exception.Message)" }
}

$script:passed = 0
function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    $script:passportalData = @{
        APIkey = 'legacy-key'; APIkeyId = 'key'; OrganizationKey = $null
        BaseURL = 'https://ca-clover.passportalmsp.com/'; AuthType = 'Auto'
    }
    $script:selectedLocation = @{ APIBase = 'uk-clover' }
    $script:response = @{ success = $true; access_token = 'test-token'; refresh_token = 'test-refresh'; expiry_time = '1800000000' }
    $script:requests = @()
    $script:prompts = @()
    $script:messages = @()
    $script:promptValue = 'prompted-organization-key'
    $script:httpError = $null
    & $Action
    $script:passed++
    Write-Host "PASS: $Name"
}

Test-Case 'Legacy HMAC and token contract remain compatible' {
    $result = Get-PassportalAuthToken -presharedSecret 'The quick brown fox jumps over the lazy dog'
    Assert-Equal $requests.Count 1
    Assert-Equal $requests[0].Uri 'https://ca-clover.passportalmsp.com/api/v2/auth/client_token'
    Assert-Equal $requests[0].Method 'Post'
    Assert-Equal $requests[0].Headers['X-KEY'] 'legacy-key'
    Assert-Equal $requests[0].Headers['X-HASH'] 'f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8'
    Assert-Equal $requests[0].Body.scope 'docs_api'
    Assert-Equal $requests[0].Body.content 'The quick brown fox jumps over the lazy dog'
    Assert-Equal $requests[0].ContentType 'application/x-www-form-urlencoded'
    Assert-Equal $requests[0].ErrorAction 'Stop'
    Assert-Equal $result.token 'test-token'
    Assert-Equal $result.headers['x-access-token'] 'test-token'
    Assert-Equal $result.refresh_token 'test-refresh'
    Assert-Equal $result.expiry_time '1800000000'
    Assert-Equal $result.auth_type 'Legacy'
    Assert-Equal $prompts.Count 0
}

Test-Case 'Legacy defaults and selected-region fallback are preserved' {
    $passportalData.Remove('AuthType')
    $passportalData.Remove('BaseURL')
    $null = Get-PassportalAuthToken
    Assert-Equal $requests[0].Uri 'https://uk-clover.passportalmsp.com/api/v2/auth/client_token'
    Assert-Equal $requests[0].Body.content 'aUa&&XUQBJXz2x&'
}

Test-Case 'sa_ key selects service-account JSON authentication' {
    $passportalData.APIkey = ' sa_example '
    $passportalData.APIkeyId = 'secret&+="\é'
    $passportalData.OrganizationKey = 'organization&+="\é'
    $passportalData.BaseURL = 'https://de-clover.passportalmsp.com'
    $result = Get-PassportalAuthToken
    Assert-Equal $requests.Count 1
    Assert-Equal $requests[0].Uri 'https://de-clover.passportalmsp.com/api/v2/auth/service_account_token'
    Assert-Equal $requests[0].Method 'Post'
    Assert-Equal $requests[0].ContentType 'application/json'
    Assert-Equal $requests[0].ErrorAction 'Stop'
    Assert-Equal $requests[0].Headers $null
    $body = $requests[0].Body | ConvertFrom-Json
    Assert-Equal $body.api_key 'sa_example'
    Assert-Equal $body.api_secret $passportalData.APIkeyId
    Assert-Equal $body.organization_key $passportalData.OrganizationKey
    Assert-Equal $body.scope 'everything'
    Assert-Equal $result.auth_type 'ServiceAccount'
    Assert-Equal $result.token 'test-token'
    Assert-Equal $result.headers['x-access-token'] 'test-token'
    Assert-Equal $result.refresh_token 'test-refresh'
    Assert-Equal $result.expiry_time '1800000000'
    Assert-Equal $prompts.Count 0
    Assert-Equal ($messages -join ' ').Contains($passportalData.APIkeyId) $false
    Assert-Equal ($messages -join ' ').Contains($passportalData.OrganizationKey) $false
}

Test-Case 'Service-account organization key is prompted with masked input' {
    $passportalData.APIkey = 'SA_example'
    $null = Get-PassportalAuthToken
    Assert-Equal $prompts.Count 1
    Assert-Equal $prompts[0].MaskInput $true
    Assert-Equal ($requests[0].Body | ConvertFrom-Json).organization_key $promptValue
}

Test-Case 'Blank organization key stops before HTTP' {
    $passportalData.APIkey = 'sa_example'
    $script:promptValue = ' '
    Assert-Throws { Get-PassportalAuthToken } '*requires an organization key*'
    Assert-Equal $requests.Count 0
}

Test-Case 'ServiceAccount override supports keys without the sa_ prefix' {
    $passportalData.AuthType = 'ServiceAccount'
    $null = Get-PassportalAuthToken
    Assert-Equal ($requests[0].Body | ConvertFrom-Json).api_key 'legacy-key'
    Assert-Equal $requests[0].Uri 'https://ca-clover.passportalmsp.com/api/v2/auth/service_account_token'
}

Test-Case 'Legacy override bypasses prefix detection' {
    $passportalData.APIkey = 'sa_example'
    $null = Get-PassportalAuthToken -authType Legacy
    Assert-Equal $requests[0].Uri 'https://ca-clover.passportalmsp.com/api/v2/auth/client_token'
    Assert-Equal $prompts.Count 0
}

Test-Case 'Invalid configured authentication type stops before HTTP' {
    $passportalData.AuthType = 'typo'
    Assert-Throws { Get-PassportalAuthToken } '*Invalid Passportal authentication type*'
    Assert-Equal $requests.Count 0
    Assert-Equal $prompts.Count 0
}

Test-Case 'Driver maps existing environment variables for either key type' {
    foreach ($key in @('legacy-key', 'sa_example')) {
        $passportalData_APIkeyID = $key
        $PassportalData_SecretKey = 'environment-secret'
        $PassportalData_OrganizationKey = 'environment-organization'
        $PassportalAuthType = $null
        . $credentialSetup
        Assert-Equal $passportalData.APIkey $key
        Assert-Equal $passportalData.APIkeyId 'environment-secret'
        Assert-Equal $passportalData.OrganizationKey 'environment-organization'
        Assert-Equal $passportalData.AuthType 'Auto'
        $null = Get-PassportalAuthToken
    }
    Assert-Equal $requests.Count 2
    Assert-Equal $requests[0].Headers['X-KEY'] 'legacy-key'
    Assert-Equal ($requests[1].Body | ConvertFrom-Json).api_key 'sa_example'
    Assert-Equal $prompts.Count 0
}

Test-Case 'Driver prompts for blank credentials and masks the secret' {
    $passportalData_APIkeyID = ' '
    $PassportalData_SecretKey = ''
    $PassportalData_OrganizationKey = $null
    $PassportalAuthType = 'Legacy'
    . $credentialSetup
    Assert-Equal $prompts.Count 2
    Assert-Equal $prompts[0].MaskInput $false
    Assert-Equal $prompts[1].MaskInput $true
    Assert-Equal $passportalData.APIkey $promptValue
    Assert-Equal $passportalData.APIkeyId $promptValue
    Assert-Equal $passportalData.AuthType 'Legacy'
}

Test-Case 'Unsupported service-account scope stops before HTTP or prompts' {
    $passportalData.APIkey = 'sa_example'
    Assert-Throws { Get-PassportalAuthToken -scope docs_api } "*requires the 'everything' scope*"
    Assert-Equal $requests.Count 0
    Assert-Equal $prompts.Count 0
}

Test-Case 'Missing key or secret stops before HTTP' {
    foreach ($property in @('APIkey', 'APIkeyId')) {
        $saved = $passportalData[$property]
        $passportalData[$property] = ' '
        Assert-Throws { Get-PassportalAuthToken } '*requires both*'
        $passportalData[$property] = $saved
    }
    Assert-Equal $requests.Count 0
}

Test-Case 'Unsuccessful and empty token responses stop both flows' {
    foreach ($key in @('legacy-key', 'sa_example')) {
        $passportalData.APIkey = $key
        foreach ($badResponse in @(
            @{ success = $false; access_token = 'unusable-token' }
            @{ success = $true; access_token = ' ' }
            @{ access_token = 'unconfirmed-token' }
            $null
        )) {
            $script:response = $badResponse
            Assert-Throws { Get-PassportalAuthToken } '*authentication failed or returned no access token*'
        }
    }
    Assert-Equal $requests.Count 8
    Assert-Equal $messages.Count 0
}

Test-Case 'HTTP failures do not fall back to another authentication method' {
    foreach ($key in @('legacy-key', 'sa_example')) {
        $passportalData.APIkey = $key
        $script:requests = @()
        $script:httpError = 'Simulated HTTP 401'
        Assert-Throws { Get-PassportalAuthToken } '*Simulated HTTP 401*'
        Assert-Equal $requests.Count 1
        Assert-Equal $messages.Count 0
    }
}

Write-Host "$script:passed authentication tests passed. No network requests were made."
