
function Get-PassportalAuthToken {
    param (
        [string]$scope,
        [string]$presharedSecret = "aUa&&XUQBJXz2x&",
        [ValidateSet('Auto', 'Legacy', 'ServiceAccount')]
        [string]$authType = ($passportalData.AuthType ?? 'Auto')
    )
    # PowerShell does not validate parameter defaults loaded from configuration.
    if (@('Auto', 'Legacy', 'ServiceAccount') -notcontains $authType) {
        throw 'Invalid Passportal authentication type. Set $PassportalAuthType to Auto, Legacy, or ServiceAccount.'
    }
    $apiKey = ([string]$passportalData.APIkey).Trim()
    $apiSecret = [string]$passportalData.APIkeyId
    if ([string]::IsNullOrWhiteSpace($apiKey) -or [string]::IsNullOrWhiteSpace($apiSecret)) {
        throw 'Passportal authentication requires both an API key / access key ID and its matching secret.'
    }

    if ($authType -eq 'Auto') {
        $authType = if ($apiKey.StartsWith('sa_', [StringComparison]::OrdinalIgnoreCase)) { 'ServiceAccount' } else { 'Legacy' }
    }
    $baseURL = $passportalData.BaseURL
    if ([string]::IsNullOrWhiteSpace($baseURL)) {
        $baseURL = "https://$($selectedLocation.APIBase).passportalmsp.com/"
    }
    $baseURL = $baseURL.TrimEnd('/')

    if ($authType -eq 'ServiceAccount') {
        if ([string]::IsNullOrWhiteSpace($scope)) { $scope = 'everything' }
        if ($scope -cne 'everything') {
            throw "Passportal service-account authentication requires the 'everything' scope."
        }
        if ([string]::IsNullOrWhiteSpace($passportalData.OrganizationKey)) {
            $passportalData.OrganizationKey = Read-Host 'Passportal organization key (required for service-account authentication)' -MaskInput
        }
        if ([string]::IsNullOrWhiteSpace($passportalData.OrganizationKey)) {
            throw 'Passportal service-account authentication requires an organization key. Set $PassportalData_OrganizationKey in your environment file.'
        }

        # https://developer.n-able.com/passportal/reference/issueserviceaccounttoken
        $body = @{
            organization_key = $passportalData.OrganizationKey
            api_key = $apiKey
            api_secret = $apiSecret
            scope = $scope
        } | ConvertTo-Json -Compress
        $response = Invoke-RestMethod -Uri "$baseURL/api/v2/auth/service_account_token" `
            -Method Post -Body $body -ContentType 'application/json' -ErrorAction Stop
    } else {
        if ([string]::IsNullOrWhiteSpace($scope)) { $scope = 'docs_api' }
        $SHAObject = [System.Security.Cryptography.HMACSHA256]::new()
        try {
            $SHAObject.Key = [Text.Encoding]::ASCII.GetBytes($apiSecret)
            $signature = $SHAObject.ComputeHash([Text.Encoding]::ASCII.GetBytes($presharedSecret))
            $stringifiedHash = [BitConverter]::ToString($signature).Replace('-', '').ToLowerInvariant()
        } finally {
            $SHAObject.Dispose()
        }
        $response = Invoke-RestMethod -Headers @{'X-KEY' = $apiKey; 'X-HASH' = $stringifiedHash} `
            -Uri "$baseURL/api/v2/auth/client_token" -Method Post `
            -Body @{'content' = $presharedSecret; 'scope' = $scope} `
            -ContentType 'application/x-www-form-urlencoded' -ErrorAction Stop
    }

    if ($response.success -ne $true -or [string]::IsNullOrWhiteSpace($response.access_token)) {
        throw "Passportal $authType authentication failed or returned no access token. Check the selected region and credentials."
    }
    Set-PrintAndLog -message "Passportal $authType authentication successful." -Color DarkBlue

    return @{
        token   = $response.access_token
        refresh_token = $response.refresh_token
        expiry_time = $response.expiry_time
        auth_type = $authType
        headers = @{ 'x-access-token' = $response.access_token }
    }
}

function ConvertTo-QueryString {
    param (
        [Parameter(Mandatory)]
        [hashtable]$QueryParams
    )

    return ($QueryParams.GetEnumerator() | ForEach-Object {
        "$([uri]::EscapeDataString($_.Key))=$([uri]::EscapeDataString($_.Value))"
    }) -join '&'
}

function Get-PassportalObjects {
    param (
        [Parameter(Mandatory)][string]$resource
    )

    $uri = "$($passportalData.BaseURL)api/v2/$resource"
    try {
        $response = Invoke-RestMethod -Uri $uri -Method Get -Headers $passportalData.Headers
        return $response
    } catch {
        # Write-Warning "Error fetching $uri $($_.Exception.Message)"
        return $null
    }
}

function Test-CSVHasHeader {
    param([string]$Path, [string[]]$ExpectedCols)
    $first = (Get-Content -Path $Path -TotalCount 1) -replace '^\uFEFF',''  # strip BOM
    # case-insensitive check that at least one of expected columns is present
    foreach ($col in $ExpectedCols) {
        if ($first -match [regex]::Escape($col)) { return $true }
    }
    return $false
}
function Get-CSVExportData {
    param(
        [Parameter(Mandatory)][string]$exportsFolder
    )

    Set-PrintAndLog -message "Checking $exportsFolder for Passportal exports..." -Color DarkBlue

    $csvData = [ordered]@{
        clients   = @()
        passwords = @()
        users     = @()
        vault     = @()
    }

    Get-ChildItem -Path $exportsFolder -Filter '*.csv' -File | Sort-Object Name | ForEach-Object {
        $fullPath = $_.FullName
        Set-PrintAndLog -message "Importing: $($_.Name)" -Color DarkBlue

        switch -Wildcard ($_.Name.ToLower()) {
            '*client*.csv' {
                $expected = @('Passportal ID','Client Name','Phone','Email')
                $hasHeader = Test-CSVHasHeader -Path $fullPath -ExpectedCols $expected
                $csv = if ($hasHeader) {
                    Import-Csv -Path $fullPath
                } else {
                    Import-Csv -Path $fullPath -Header $expected
                }
                $csvData.clients = $csv
            }
            '*password*.csv' {
                $expected = @('Passportal ID (BLANK)','Credential','Username','Password','Description','Expires (Yes/No)','Notes','URL','Folder(Optional)','TOTP Secret')
                $hasHeader = Test-CSVHasHeader -Path $fullPath -ExpectedCols $expected
                $csv = if ($hasHeader) {
                    Import-Csv -Path $fullPath
                } else {
                    Import-Csv -Path $fullPath -Header $expected
                }
                $csvData.passwords = $csv
            }
            '*user*.csv' {
                $expected = @('Passportal ID (BLANK)','Last Name','First Name','Email','Phone')
                $hasHeader = Test-CSVHasHeader -Path $fullPath -ExpectedCols $expected
                $csv = if ($hasHeader) {
                    Import-Csv -Path $fullPath
                } else {
                    Import-Csv -Path $fullPath -Header $expected
                }
                $csvData.users = $csv
            }
            '*vault*.csv' {
                $expected = @('Passportal ID (BLANK)','Credential','Username','Password','Description','Expires (Yes/No)','Notes','URL','Folder(Optional)','TOTP Secret')
                $hasHeader = Test-CSVHasHeader -Path $fullPath -ExpectedCols $expected
                $csv = if ($hasHeader) {
                    Import-Csv -Path $fullPath
                } else {
                    Import-Csv -Path $fullPath -Header $expected
                }
                $csvData.vault = $csv
            }
            Default {
                Set-PrintAndLog -message "Skipping unknown CSV: $($_.Name)" -Color DarkYellow
            }
        }
    }

    return $csvData
}

function Get-PPPropertyValue {
    param(
        $Object,
        [Parameter(Mandatory)][string]$Name
    )

    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) {
            if ("$key" -ieq $Name) { return $Object[$key] }
        }
        return $null
    }

    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

function Test-PPProperty {
    param(
        $Object,
        [Parameter(Mandatory)][string]$Name
    )

    if ($null -eq $Object) { return $false }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) {
            if ("$key" -ieq $Name) { return $true }
        }
        return $false
    }

    return $null -ne $Object.PSObject.Properties[$Name]
}

function ConvertTo-PassportalLookupKey {
    param(
        [AllowNull()]$Text
    )

    if ($null -eq $Text) { return "" }
    if (-not $script:PassportalLookupKeyCache) { $script:PassportalLookupKeyCache = @{} }
    $cacheKey = "$Text"
    if ($script:PassportalLookupKeyCache.ContainsKey($cacheKey)) { return $script:PassportalLookupKeyCache[$cacheKey] }

    $s = [System.Net.WebUtility]::HtmlDecode([System.Net.WebUtility]::UrlDecode("$Text"))
    $s = $s.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = [System.Text.StringBuilder]::new()
    foreach ($ch in $s.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }

    $s = $sb.ToString().ToLowerInvariant()
    $s = $s -replace '&', ' and '
    $s = $s -replace '\((?:yyyy|yy|mm|dd|[-/ ]|\d){2,}\)', ' '
    $s = $s -replace '\(s\)', 's'
    $s = $s -replace '[^a-z0-9]+', ' '
    $s = ($s -replace '\s+', ' ').Trim()
    $script:PassportalLookupKeyCache[$cacheKey] = $s
    return $s
}

function Get-PassportalLookupKeys {
    param(
        [AllowNull()]$Text
    )

    $key = ConvertTo-PassportalLookupKey $Text
    if ([string]::IsNullOrWhiteSpace($key)) { return @() }
    if (-not $script:PassportalLookupKeysCache) { $script:PassportalLookupKeysCache = @{} }
    if ($script:PassportalLookupKeysCache.ContainsKey($key)) { return $script:PassportalLookupKeysCache[$key] }

    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($candidate in @(
        $key
        ($key -replace '\burl\b', 'website')
        ($key -replace '\bwebsite\b', 'url')
        ($key -replace '\bip address(es)?\b', 'ip')
        ($key -replace '\bip addresses\b', 'ip')
        ($key -replace '\bmac address(es)?\b', 'mac address')
        ($key -replace '\bgateways\b', 'gateway')
        ($key -replace '\bservers\b', 'server')
        ($key -replace '\bdomains\b', 'domain')
        ($key -replace '\bcurrent\b', '')
        ($key -replace '\bprimary\b', '')
        ($key -replace '\bdefault\b', '')
    )) {
        $candidate = ($candidate -replace '\s+', ' ').Trim()
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and -not $keys.Contains($candidate)) {
            [void]$keys.Add($candidate)
        }
    }

    $singular = (($key -split '\s+') | ForEach-Object {
        if ($_.Length -gt 3 -and $_.EndsWith('s')) { $_.Substring(0, $_.Length - 1) } else { $_ }
    }) -join ' '
    if (-not [string]::IsNullOrWhiteSpace($singular) -and -not $keys.Contains($singular)) {
        [void]$keys.Add($singular)
    }

    $result = $keys.ToArray()
    $script:PassportalLookupKeysCache[$key] = $result
    return $result
}

function Get-PassportalFieldAliases {
    param(
        [Parameter(Mandatory)][string]$Label
    )

    if (-not $script:PassportalFieldAliases) {
        $script:PassportalFieldAliases = @{
            "Asset Name" = @("Name", "Device Name", "Hostname")
            "Device Name" = @("Name", "Asset Name", "Hostname")
            "Application Name" = @("Name", "Title", "Software", "Software Name")
            "Folder Name" = @("Name", "Share Name", "Path")
            "Share Name" = @("Name", "Folder Name")
            "Software" = @("Software Name", "Application Name", "Name")
            "Software Name" = @("Software", "Application Name", "Name")
            "Primary IP" = @("IP Address", "IP Address(s)", "IP Addresses", "Primary IP Address", "Management IP Address")
            "IP Address" = @("IP Address(s)", "IP Addresses", "Primary IP", "Management IP Address")
            "MAC Address" = @("MAC Address(s)", "Primary MAC Address", "MAC Addresses")
            "Gateway(S)" = @("Gateway", "Default Gateway", "Gateways")
            "DNS Servers" = @("DNS Server(S)", "DNS Server", "DNS")
            "Domain(s)" = @("Domains", "Domain")
            "WebMail URL" = @("Webmail", "Webmail URL", "Portal URL", "URL")
            "Vendor Website" = @("Website", "URL", "Portal URL")
            "Support Email" = @("Support Email Address", "Email")
            "Support Phone Number" = @("Support Phone", "Phone")
            "Backup Description" = @("Backup Job Description", "Description")
            "Backup Interval" = @("Backup Frequency", "Frequency")
            "Local Backup Server(S)" = @("Protected Servers", "Servers", "Local Backup Servers")
            "Next Test Restore Date" = @("Next Restore Verification Date", "Restore Verification Date")
            "Last Successful Backup" = @("Last Backup", "Last Successful Backup Date")
            "License Key(S)" = @("License Key", "License Keys", "Product Key")
            "Renewal Date" = @("Expiration Date", "Expiry Date", "Renew Date")
            "Expiration Date" = @("Expiry Date", "Renewal Date", "Expires")
            "SANs" = @("Subject Alternative Names", "SAN", "Alternative Names")
            "Phone" = @("Phone Number", "Main Number", "Support Phone")
            "Email" = @("Email Address", "Support Email", "Webmail")
            "Notes" = @("Note", "Description", "Details")
            "Details" = @("Notes", "Description")
            "State" = @("Province", "Region")
            "Address 1" = @("Address", "Street Address", "Address Line 1")
            "Address 2" = @("Address Line 2", "Suite", "Unit")
        }
    }

    $out = [System.Collections.Generic.List[string]]::new()
    [void]$out.Add($Label)
    foreach ($key in $script:PassportalFieldAliases.Keys) {
        if ($key -ieq $Label) {
            foreach ($alias in $script:PassportalFieldAliases[$key]) {
                if (-not $out.Contains($alias)) { [void]$out.Add($alias) }
            }
        }
    }

    return $out.ToArray()
}

function Test-PassportalMeaningfulValue {
    param(
        [AllowNull()]$Value
    )

    if ($null -eq $Value) { return $false }
    if ($Value -is [array]) { return @($Value | Where-Object { Test-PassportalMeaningfulValue $_ }).Count -gt 0 }

    $s = "$Value"
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }
    $s = $s.Trim()
    return $s -notin @(
        "Please Select",
        "Select",
        "-- Select --",
        "None",
        "N/A",
        "NA",
        "Not Applicable",
        "Not Available",
        "Unavailable",
        "NULL",
        "null"
    )
}

function ConvertTo-PassportalIdString {
    param(
        [AllowNull()]$Value
    )

    if (-not (Test-PassportalMeaningfulValue $Value)) { return $null }
    $id = "$Value".Trim()
    if ($id -eq "0") { return $null }
    return $id
}

function Resolve-PPValue {
    param(
        $Node,
        [int]$Depth = 0
    )

    if ($null -eq $Node) { return $null }
    if ($Depth -gt 12) {
        try { return ($Node | ConvertTo-Json -Depth 6 -Compress) } catch { return "$Node" }
    }

    if ($Node -is [string]) {
        return ([System.Net.WebUtility]::HtmlDecode($Node) -replace "\r\n?", "`n").Trim()
    }
    if ($Node -is [ValueType]) { return $Node }

    if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string] -and $Node -isnot [System.Collections.IDictionary] -and -not (Test-PPProperty -Object $Node -Name 'value')) {
        $values = [System.Collections.Generic.List[string]]::new()
        foreach ($item in $Node) {
            $resolved = Resolve-PPValue -Node $item -Depth ($Depth + 1)
            if (Test-PassportalMeaningfulValue $resolved) {
                foreach ($line in @("$resolved" -split "`r?`n")) {
                    $line = $line.Trim()
                    if (Test-PassportalMeaningfulValue $line -and -not $values.Contains($line)) {
                        [void]$values.Add($line)
                    }
                }
            }
        }
        if ($values.Count -gt 0) { return ($values -join "`n") }
        return $null
    }

    $resolvedObject = Get-PPPropertyValue -Object $Node -Name 'resolvedObject'
    if ($null -ne $resolvedObject) {
        $resolved = Resolve-PPValue -Node $resolvedObject -Depth ($Depth + 1)
        if (Test-PassportalMeaningfulValue $resolved) { return $resolved }
    }

    $attribute = Get-PPPropertyValue -Object $Node -Name 'attribute'
    if ($null -ne $attribute) {
        $resolved = Resolve-PPValue -Node $attribute -Depth ($Depth + 1)
        if (Test-PassportalMeaningfulValue $resolved) { return $resolved }
    }

    if (Test-PPProperty -Object $Node -Name 'value') {
        $resolved = Resolve-PPValue -Node (Get-PPPropertyValue -Object $Node -Name 'value') -Depth ($Depth + 1)
        if (Test-PassportalMeaningfulValue $resolved) { return $resolved }
    }

    foreach ($propertyName in @('text', 'name', 'label', 'title', 'displayName', 'id')) {
        if (Test-PPProperty -Object $Node -Name $propertyName) {
            $resolved = Resolve-PPValue -Node (Get-PPPropertyValue -Object $Node -Name $propertyName) -Depth ($Depth + 1)
            if (Test-PassportalMeaningfulValue $resolved) { return $resolved }
        }
    }

    $props = @($Node.PSObject.Properties | Where-Object { $_.MemberType -match 'Property' -and $_.Name -notin @('type') })
    if ($props.Count -eq 1) {
        return Resolve-PPValue -Node $props[0].Value -Depth ($Depth + 1)
    }
    if ($props.Count -gt 1) {
        $hasMeaningfulProperty = $false
        foreach ($prop in $props) {
            $propValue = Resolve-PPValue -Node $prop.Value -Depth ($Depth + 1)
            if (Test-PassportalMeaningfulValue $propValue) {
                $hasMeaningfulProperty = $true
                break
            }
        }
        if (-not $hasMeaningfulProperty) { return $null }
    }

    try { return ($Node | ConvertTo-Json -Depth 8 -Compress) } catch { return "$Node" }
}

function Get-PassportalFieldEntries {
    param(
        [AllowNull()]$ppFields
    )

    $entries = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $ppFields) { return $entries.ToArray() }

    if (Test-PPProperty -Object $ppFields -Name 'Fields') {
        $nested = Get-PPPropertyValue -Object $ppFields -Name 'Fields'
        foreach ($entry in (Get-PassportalFieldEntries -ppFields $nested)) {
            [void]$entries.Add($entry)
        }
        return $entries.ToArray()
    }

    if ($ppFields -is [System.Collections.IEnumerable] -and $ppFields -isnot [string] -and $ppFields -isnot [System.Collections.IDictionary]) {
        foreach ($item in $ppFields) {
            foreach ($entry in (Get-PassportalFieldEntries -ppFields $item)) {
                [void]$entries.Add($entry)
            }
        }
        return $entries.ToArray()
    }

    $properties = if ($ppFields -is [System.Collections.IDictionary]) {
        $ppFields.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = "$($_.Key)"; Value = $_.Value } }
    } else {
        $ppFields.PSObject.Properties
    }

    foreach ($prop in $properties) {
        if ($prop.Name -ieq 'tags') { continue }
        if ($prop.Name -ieq 'name' -and -not (Test-PPProperty -Object $prop.Value -Name 'value')) { continue }
        if ($null -eq $prop.Value) { continue }

        $innerName = Get-PPPropertyValue -Object $prop.Value -Name 'name'
        $description = Get-PPPropertyValue -Object $prop.Value -Name 'description'
        $label = if (Test-PassportalMeaningfulValue $innerName) { "$innerName" } else { "$($prop.Name)" }

        [void]$entries.Add([pscustomobject]@{
            Key = "$($prop.Name)"
            Label = $label
            Description = $description
            Raw = $prop.Value
        })
    }

    return $entries.ToArray()
}

function Get-PassportalFieldMatchScore {
    param(
        [Parameter(Mandatory)][string]$TargetLabel,
        [Parameter(Mandatory)][string]$SourceLabel
    )

    $target = ConvertTo-PassportalLookupKey $TargetLabel
    $source = ConvertTo-PassportalLookupKey $SourceLabel
    if ([string]::IsNullOrWhiteSpace($target) -or [string]::IsNullOrWhiteSpace($source)) { return 0 }
    if (-not $script:PassportalMatchScoreCache) { $script:PassportalMatchScoreCache = @{} }
    $cacheKey = "$target|$source"
    if ($script:PassportalMatchScoreCache.ContainsKey($cacheKey)) { return $script:PassportalMatchScoreCache[$cacheKey] }
    if ($target -eq $source) { return 100 }

    $targetTokens = @($target -split '\s+' | Where-Object { $_ })
    $sourceTokens = @($source -split '\s+' | Where-Object { $_ })
    if ($targetTokens.Count -eq 0 -or $sourceTokens.Count -eq 0) {
        $script:PassportalMatchScoreCache[$cacheKey] = 0
        return 0
    }

    $targetSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$targetTokens, [System.StringComparer]::OrdinalIgnoreCase)
    $sourceSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$sourceTokens, [System.StringComparer]::OrdinalIgnoreCase)
    $intersection = 0
    foreach ($token in $targetSet) {
        if ($sourceSet.Contains($token)) { $intersection++ }
    }

    if ($intersection -eq 0) {
        $script:PassportalMatchScoreCache[$cacheKey] = 0
        return 0
    }

    $coverage = $intersection / $targetSet.Count
    $subsetBonus = if ($intersection -eq $targetSet.Count) { 20 } else { 0 }
    $score = [int]([Math]::Round(($coverage * 80) + $subsetBonus))
    $script:PassportalMatchScoreCache[$cacheKey] = $score
    return $score
}

function New-PassportalFieldLookup {
    param(
        [AllowNull()]$ppFields
    )

    $entries = @(Get-PassportalFieldEntries -ppFields $ppFields)
    $lookup = @{}
    foreach ($entry in $entries) {
        $value = Resolve-PPValue $entry.Raw
        $entry | Add-Member -NotePropertyName Value -NotePropertyValue $value -Force
        $entry | Add-Member -NotePropertyName IsMeaningful -NotePropertyValue (Test-PassportalMeaningfulValue $value) -Force

        foreach ($label in @($entry.Label, $entry.Key)) {
            foreach ($key in (Get-PassportalLookupKeys $label)) {
                if (-not $lookup.ContainsKey($key)) { $lookup[$key] = [System.Collections.Generic.List[object]]::new() }
                [void]$lookup[$key].Add($entry)
            }
        }
    }

    return @{
        Entries = $entries
        Lookup = $lookup
    }
}

function Find-PassportalFieldEntryInLookup {
    param(
        [Parameter(Mandatory)]$FieldLookup,
        [Parameter(Mandatory)][string[]]$Labels
    )

    $entries = @($FieldLookup.Entries)
    $lookup = $FieldLookup.Lookup
    if ($entries.Count -eq 0) { return $null }

    foreach ($label in $Labels) {
        foreach ($alias in (Get-PassportalFieldAliases -Label $label)) {
            foreach ($key in (Get-PassportalLookupKeys $alias)) {
                if ($lookup.ContainsKey($key)) {
                    foreach ($entry in $lookup[$key]) {
                        if ($entry.IsMeaningful) { return $entry }
                    }
                }
            }
        }
    }

    $best = $null
    $bestScore = 0
    foreach ($entry in $entries) {
        foreach ($label in $Labels) {
            foreach ($alias in (Get-PassportalFieldAliases -Label $label)) {
                $score = Get-PassportalFieldMatchScore -TargetLabel $alias -SourceLabel $entry.Label
                if ($score -gt $bestScore) {
                    $best = $entry
                    $bestScore = $score
                }
            }
        }
    }

    if ($bestScore -ge 65 -and $best.IsMeaningful) { return $best }
    return $null
}

function Find-PassportalFieldEntry {
    param(
        [AllowNull()]$ppFields,
        [Parameter(Mandatory)][string[]]$Labels
    )

    $fieldLookup = New-PassportalFieldLookup -ppFields $ppFields
    return Find-PassportalFieldEntryInLookup -FieldLookup $fieldLookup -Labels $Labels
}

function Find-PassportalFieldValue {
    param(
        [AllowNull()]$ppFields,
        [Parameter(Mandatory)][string[]]$Labels
    )

    $entry = Find-PassportalFieldEntry -ppFields $ppFields -Labels $Labels
    if ($null -eq $entry) { return $null }
    return $entry.Value
}

function Find-PassportalFieldValueInLookup {
    param(
        [Parameter(Mandatory)]$FieldLookup,
        [Parameter(Mandatory)][string[]]$Labels
    )

    $entry = Find-PassportalFieldEntryInLookup -FieldLookup $FieldLookup -Labels $Labels
    if ($null -eq $entry) { return $null }
    return $entry.Value
}

function Get-CoercedDate {
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputDate,

        [datetime]$Cutoff = [datetime]'1000-01-01',

        [ValidateSet('DD.MM.YYYY','YYYY.MM.DD','MM/DD/YYYY')]
        [string]$OutputFormat = 'MM/DD/YYYY'
    )

    $invariantCulture = [System.Globalization.CultureInfo]::InvariantCulture

    if ($null -eq $InputDate) { return $null }
    if ($InputDate -is [datetime]) {
        $date = [datetime]$InputDate
    } else {
        $text = "$InputDate".Trim()
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }

        $formats = @(
            'MM/dd/yyyy HH:mm:ss',
            'MM/dd/yyyy hh:mm:ss tt',
            'MM/dd/yyyy',
            'M/d/yyyy',
            'yyyy-MM-dd',
            'yyyy-M-d',
            'yyyy.MM.dd',
            'yyyy.M.d',
            'dd.MM.yyyy',
            'd.M.yyyy',
            'yyyy/MM/dd',
            'yyyy/M/d',
            'yyyy-MM-ddTHH:mm:ss',
            'yyyy-MM-ddTHH:mm:ssK',
            'yyyy-MM-ddTHH:mm:ss.fffK'
        )

        $date = [datetime]::MinValue
        $ok = $false
        foreach ($format in $formats) {
            if ([datetime]::TryParseExact($text, $format, $invariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$date)) {
                $ok = $true
                break
            }
        }

        if (-not $ok -and -not [datetime]::TryParse($text, $invariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$date)) {
            return $null
        }
    }

    if ($date -lt $Cutoff) { return $null }

    switch ($OutputFormat) {
        'DD.MM.YYYY' { return $date.ToString('dd.MM.yyyy', $invariantCulture) }
        'YYYY.MM.DD' { return $date.ToString('yyyy.MM.dd', $invariantCulture) }
        'MM/DD/YYYY' { return $date.ToString('MM/dd/yyyy', $invariantCulture) }
    }
}

function ConvertTo-HuduAssetFieldValue {
    param(
        [AllowNull()]$Value,
        [string]$FieldType = "Text",
        [string]$FieldLabel
    )

    $resolved = Resolve-PPValue $Value
    if (-not (Test-PassportalMeaningfulValue $resolved)) { return $null }
    $s = "$resolved"
    $s = ($s -replace "\r\n?", "`n").Trim()
    if ($FieldLabel -and (ConvertTo-PassportalLookupKey $s) -eq (ConvertTo-PassportalLookupKey $FieldLabel)) { return $null }

    if ($FieldType -ieq "Date") {
        return Get-CoercedDate -InputDate $resolved -OutputFormat 'MM/DD/YYYY'
    }

    return $s
}

function Get-PassportalDocumentFields {
    param(
        [AllowNull()]$Detail
    )

    if ($null -eq $Detail) { return @{} }
    $fields = Get-PPPropertyValue -Object $Detail -Name 'Fields'
    if ($null -eq $fields) { $fields = Get-PPPropertyValue -Object $Detail -Name 'details' }
    if ($null -ne $fields -and (Test-PPProperty -Object $fields -Name 'Fields')) {
        $nested = Get-PPPropertyValue -Object $fields -Name 'Fields'
        if ($null -ne $nested) { return $nested }
    }
    if ($null -ne $fields) { return $fields }
    return $Detail
}

function Get-TopLevelFieldforAsset {
    param (
        [Parameter(Mandatory)]
        $data,
        [string]$doctype,
        [int]$layoutId,
        [int]$companyId,
        $fields,
        $fieldLookup,
        [AllowNull()][AllowEmptyCollection()][System.Collections.Generic.List[object]]$MappedSourceEntries
    )

    if ($null -eq $fieldLookup) { $fieldLookup = New-PassportalFieldLookup -ppFields $fields }
    $nameEntry = Find-PassportalFieldEntryInLookup -FieldLookup $fieldLookup -Labels @("Asset Name", "Name", "Device Name", "Hostname", "Title")
    $name = ConvertTo-HuduAssetFieldValue ($data.label ?? $data.name ?? $nameEntry.Value ?? "Unnamed $doctype")
    if (-not (Test-PassportalMeaningfulValue $name)) { $name = "Unnamed $doctype" }
    if ($null -ne $MappedSourceEntries -and $null -ne $nameEntry -and
        (ConvertTo-HuduAssetFieldValue $nameEntry.Value) -ceq $name) { $MappedSourceEntries.Add($nameEntry) }

    $props = @{
        AssetLayoutId = $layoutId
        name          = $name
        companyId     = $companyId
    }

    $optionalProps = @(
        @{ name = "PrimaryMail"; labels = @("Webmail", "WebMail URL", "Email", "Email Address", "Support Email", "Support Email Address") }
        @{ name = "PrimaryModel"; labels = @("Model", "Version") }
        @{ name = "PrimaryManufacturer"; labels = @("Manufacturer", "Manufactured", "Manufactured By") }
        @{ name = "PrimarySerial"; labels = @("Serial Number", "Serial") }
    )

    foreach ($prop in $optionalProps) {
        $entry = Find-PassportalFieldEntryInLookup -FieldLookup $fieldLookup -Labels $prop.labels
        $resolved = ConvertTo-HuduAssetFieldValue $entry.Value
        foreach ($label in $prop.labels) {
            if ($resolved -and (ConvertTo-PassportalLookupKey $resolved) -eq (ConvertTo-PassportalLookupKey $label)) {
                $resolved = $null
                break
            }
        }
        if (Test-PassportalMeaningfulValue $resolved) {
            $props[$prop.name] = $resolved
            if ($null -ne $MappedSourceEntries) { $MappedSourceEntries.Add($entry) }
            Write-Verbose "Found optional asset property $($prop.name) = $resolved"
        }
    }

    return $props
}

function Test-PassportalPopulatedFieldValue {
    param([AllowNull()]$Value, [int]$Depth = 0)

    if ($null -eq $Value -or $Depth -gt 20) { return $false }
    if ($Value -is [string] -or $Value -is [ValueType]) { return Test-PassportalMeaningfulValue $Value }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [System.Collections.IDictionary]) {
        foreach ($item in $Value) {
            if (Test-PassportalPopulatedFieldValue -Value $item -Depth ($Depth + 1)) { return $true }
        }
    } else {
        $properties = if ($Value -is [System.Collections.IDictionary]) {
            $Value.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Value = $_.Value } }
        } else { $Value.PSObject.Properties }
        foreach ($property in $properties) {
            if ($property.Name -ine 'type' -and
                (Test-PassportalPopulatedFieldValue -Value $property.Value -Depth ($Depth + 1))) { return $true }
        }
    }
    return $false
}

function Get-PassportalNotesText {
    param([AllowNull()][AllowEmptyCollection()][object[]]$Entries)

    $texts = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $Entries) {
        if ("$($entry.Label)".Trim() -ine 'Notes') { continue }
        # Read the actual value: Resolve-PPValue can fall back to the field's
        # name when a value is empty, and Notes must never contain that label.
        $value = if (Test-PPProperty -Object $entry.Raw -Name 'value') {
            Get-PPPropertyValue -Object $entry.Raw -Name 'value'
        } else { $entry.Raw }
        $text = if ($value -is [string]) { $value } else { Get-PPPropertyValue -Object $value -Name 'text' }
        if ($text -isnot [string] -or [string]::IsNullOrWhiteSpace($text)) { continue }
        $text = $text -replace "\r\n?", "`n"
        if (-not $texts.Contains($text)) { $texts.Add($text) }
    }
    if ($texts.Count) { return $texts -join "`n`n" }
    return $null
}

function Get-NormalizedPassportalFields {
    param(
        [Parameter(Mandatory)] $ppFields,   # hashtable/psobject: Passportal .Fields bag
        [Parameter(Mandatory)][array]$fieldMap, # Hudu layout fields (with .label)
        [AllowNull()]$passportalId,
        $fieldLookup,
        [AllowNull()][AllowEmptyCollection()][System.Collections.Generic.List[object]]$MappedSourceEntries,
        [AllowNull()][AllowEmptyCollection()][System.Collections.Generic.List[object]]$UnmappedFields,
        [string]$Doctype
    )

    if ($null -eq $fieldLookup) { $fieldLookup = New-PassportalFieldLookup -ppFields $ppFields }
    $used = [System.Collections.Generic.HashSet[object]]::new()
    foreach ($entry in $MappedSourceEntries) { [void]$used.Add($entry) }
    $result = @{}
    foreach ($field in $fieldMap) {
        $label = $field.label
        if (-not $label) { continue }
        if ($label -ieq "PassPortalID") { continue }

        if ($label -ieq 'Notes') {
            $notesEntries = @($fieldLookup.Entries | Where-Object { $_.Label.Trim() -ieq 'Notes' })
            $notes = Get-PassportalNotesText -Entries $notesEntries
            if (-not [string]::IsNullOrWhiteSpace($notes)) {
                $result[$label] = if ($field.field_type -ieq 'RichText') {
                    [System.Net.WebUtility]::HtmlEncode($notes) -replace "`n", '<br>'
                } else { $notes }
                foreach ($entry in $notesEntries) { [void]$used.Add($entry) }
            }
            continue
        }

        $matched = Find-PassportalFieldEntryInLookup -FieldLookup $fieldLookup -Labels @($label)
        if ($matched) {
            $val = ConvertTo-HuduAssetFieldValue -Value $matched.Value -FieldType ($field.field_type ?? "Text") -FieldLabel $label
            if (Test-PassportalMeaningfulValue $val) {
                $result[$label] = $val
                [void]$used.Add($matched)
            }
        }
    }

    $passportalIdText = ConvertTo-PassportalIdString $passportalId
    if ($passportalIdText) { $result['PassPortalID'] = $passportalIdText }

    if ($null -ne $UnmappedFields) {
        foreach ($entry in $fieldLookup.Entries) {
            if ($used.Contains($entry)) { continue }
            $rawValue = if ($entry.Raw -is [string] -or $entry.Raw -is [ValueType]) {
                $entry.Raw
            } else { Get-PPPropertyValue -Object $entry.Raw -Name 'value' }
            if (-not (Test-PassportalPopulatedFieldValue $rawValue)) { continue }
            $UnmappedFields.Add([pscustomobject]@{
                Doctype = $Doctype; PassportalId = $passportalIdText; FieldLabel = $entry.Label
            })
        }
    }

    return $result
}
