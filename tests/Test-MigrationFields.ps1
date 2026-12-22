# Run with: pwsh -NoProfile -File ./tests/Test-MigrationFields.ps1
# Uses synthetic documents and Hudu test doubles; no API connections are made.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../helpers/passportal.ps1')
. (Join-Path $PSScriptRoot '../helpers/passportal-layoutmap.ps1')
$transferJob = Join-Path $PSScriptRoot '../jobs/transfer-companies-assets-layouts.ps1'
$migrationFieldTestState = @{}
$testLogs = Join-Path ([System.IO.Path]::GetTempPath()) "PassportalFields-$([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $testLogs

function Assert-Equal {
    param($Actual, $Expected)
    if ($Actual -cne $Expected) { throw "Expected '$Expected', got '$Actual'." }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern)
    $caught = $null
    try { $null = & $Action } catch { $caught = $_ }
    if (-not $caught -or $caught.Exception.Message -notlike $Pattern) { throw 'Expected an exception matching the specified pattern.' }
}

function New-TestFields {
    param([string]$Notes = "Support & service <team>`nOffice: 123")
    [ordered]@{
        '4' = @{ name = 'NOTES'; value = @{ type = 'string'; text = $Notes } }
    }
}

function Reset-TestState {
    $migrationFieldTestState.calls = [System.Collections.Generic.List[object]]::new()
    $migrationFieldTestState.failLayout = $false
    $migrationFieldTestState.layout = [pscustomobject]@{
        id = 10; name = 'Printing'; active = $true; icon = 'fas fa-print'
        fields = @([pscustomobject]@{
            id = 12; label = 'Serial Number'; field_type = 'Text'; position = 5; required = $true
        })
    }
    $migrationFieldTestState.created = @()
}

function Get-HuduAssetLayouts {
    [CmdletBinding()]param([int]$LayoutId)
    Assert-Equal $LayoutId 10
    $migrationFieldTestState.layout | ConvertTo-Json -Depth 30 | ConvertFrom-Json -Depth 30
}

function Set-HuduAssetLayout {
    [CmdletBinding(SupportsShouldProcess)]param([int]$Id, [array]$Fields)
    $migrationFieldTestState.calls.Add([pscustomobject]@{ Command = 'Set-HuduAssetLayout'; Fields = $Fields })
    if (-not $migrationFieldTestState.failLayout) {
        $migrationFieldTestState.layout.fields = @(ConvertTo-Json -InputObject $Fields -Depth 30 | ConvertFrom-Json -Depth 30)
    }
    [pscustomobject]@{ asset_layout = $migrationFieldTestState.layout }
}

function Get-HuduCompanies { [pscustomobject]@{ id = 1; name = 'Client' } }
function Get-HuduCompanyFromName { param($CompanyName, $HuduCompanies, $deepCompanySearch) Get-HuduCompanies }
function Get-HuduAssets { [CmdletBinding()]param([int]$CompanyId, [int]$AssetLayoutId) }
function Set-Capitalized { param([string]$Text) $Text.Substring(0, 1).ToUpperInvariant() + $Text.Substring(1) }
function Get-PercentDone { param($current, $Total) 0 }
function Set-PrintAndLog { param($message, $Color) }
function Get-JsonString { param($Object) '' }
function Write-ErrorObjectsToFile { param($ErrorObject, $Name) throw "Unexpected migration error: $Name" }

function New-HuduAsset {
    [CmdletBinding()]param([int]$AssetLayoutId, [string]$Name, [int]$CompanyId, $Fields,
        $PrimaryMail, $PrimaryModel, $PrimaryManufacturer, $PrimarySerial)
    $asset = [pscustomobject]@{
        id = 201; company_id = $CompanyId; asset_layout_id = $AssetLayoutId; name = $Name
        fields = @(foreach ($key in $Fields.Keys) { [pscustomobject]@{ label = $key; value = $Fields[$key] } })
    }
    $migrationFieldTestState.created += $asset
    [pscustomobject]@{ asset = $asset }
}

function Invoke-TestTransfer {
    param([switch]$IncludeUnmapped)
    $fields = New-TestFields
    if ($IncludeUnmapped) { $fields['7'] = @{ name = 'Custom Rack'; value = @{ text = 'Rack 2' } } }
    $fields['8'] = @{ name = 'Empty Custom'; value = @{ text = '' } }
    $client = [pscustomobject]@{ id = 1; name = 'Client'; decodedName = 'Client' }
    $passportalData = @{
        Clients = @($client); docTypes = @('printing')
        Documents = @([pscustomobject]@{
            doctype = 'printing'; client = $client; queryParams = @{ clientId = 1 }
            data = @([pscustomobject]@{ id = 101; label = 'Printer'; client_id = 1 })
            details = @([pscustomobject]@{ ID = 101; Fields = $fields })
        })
    }
    $HuduData = @{ Data = @{ assetlayouts = @($migrationFieldTestState.layout) } }
    $alwaysCreateCompanies = $false
    $CreatedAssets = @(); $CreatedCompanies = @(); $CreatedLayouts = @(); $MatchedCompanies = @()
    $RunSummary = @{ Warnings = [System.Collections.ArrayList]::new() }
    $logsFolder = $testLogs
    . $transferJob
    [pscustomobject]@{ Unmapped = $UnmappedPassportalFields; Warnings = $RunSummary.Warnings }
}

$passed = 0
function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    Reset-TestState
    & $Action
    $script:passed++
    Write-Host "PASS: $Name"
}

try {
    Test-Case 'Every supported doctype has a single RichText Notes field' {
        foreach ($doctype in @($PassportalLayoutDefaults.Keys) + @('unknown_custom_type')) {
            $map = @(Get-PassportalFieldMapForType $doctype)
            $notes = @($map | Where-Object label -eq 'Notes')
            Assert-Equal $notes.Count 1
            Assert-Equal $notes[0].field_type 'RichText'
            Assert-Equal @($map | Where-Object label -eq 'PassPortalID').Count 1
        }
    }

    Test-Case 'Multiple exact NOTES values combine with encoded text and line breaks' {
        $fields = New-TestFields
        $fields['91'] = @{ name = 'Notes'; value = @{ text = 'Second note' } }
        $fields['92'] = @{ name = 'Operating System Notes'; value = @{ text = 'Separate field' } }
        $result = Get-NormalizedPassportalFields -ppFields $fields -fieldMap @(@{ label = 'Notes'; field_type = 'RichText' }) -passportalId 101
        Assert-Equal $result.Notes 'Support &amp; service &lt;team&gt;<br>Office: 123<br><br>Second note'
        Assert-Equal $result.PassPortalID '101'
    }

    Test-Case 'Blank Notes never fall back to the field label or other note labels' {
        $fields = New-TestFields -Notes ''
        $fields['19'] = @{ name = 'Additional Notes'; value = @{ text = 'Other notes' } }
        $fields['20'] = @{ name = 'Description'; value = @{ text = 'Different field' } }
        $result = Get-NormalizedPassportalFields -ppFields $fields -fieldMap @(@{ label = 'Notes'; field_type = 'RichText' })
        Assert-Equal $result.ContainsKey('Notes') $false
    }

    Test-Case 'Text Notes fields retain plain text and literal Notes content is preserved' {
        $result = Get-NormalizedPassportalFields -ppFields (New-TestFields) -fieldMap @(@{ label = 'Notes'; field_type = 'Text' })
        Assert-Equal $result.Notes "Support & service <team>`nOffice: 123"
        $result = Get-NormalizedPassportalFields -ppFields (New-TestFields -Notes 'Notes') -fieldMap @(@{ label = 'Notes'; field_type = 'RichText' })
        Assert-Equal $result.Notes 'Notes'
    }

    Test-Case 'Reused layouts gain missing mapped fields while preserving IDs and settings' {
        $result = Sync-PassportalLayoutFields -LayoutId 10 -FieldMap (Get-PassportalFieldMapForType printing)
        Assert-Equal $result.fields[0].id 12
        Assert-Equal $result.fields[0].required $true
        Assert-Equal $result.fields[0].position 5
        Assert-Equal $result.active $true
        Assert-Equal @($result.fields | Where-Object label -eq 'Notes').Count 1
        Assert-Equal @($result.fields | Where-Object label -eq 'PassPortalID').Count 1
        Assert-Equal @($result.fields | Where-Object label -eq 'Connection Type').Count 1
        Assert-Equal $migrationFieldTestState.calls.Count 1
    }

    Test-Case 'Complete layouts are left alone, including existing Text Notes' {
        $migrationFieldTestState.layout.fields += [pscustomobject]@{ id = 13; label = 'Notes'; field_type = 'Text'; position = 6 }
        $result = Sync-PassportalLayoutFields -LayoutId 10 -FieldMap @(@{ label = 'Notes'; field_type = 'RichText' })
        Assert-Equal $migrationFieldTestState.calls.Count 0
        Assert-Equal ($result.fields | Where-Object label -eq 'Notes').field_type 'Text'
    }

    Test-Case 'Incompatible Notes types stop synchronization before a write' {
        $migrationFieldTestState.layout.fields += [pscustomobject]@{ id = 13; label = 'Notes'; field_type = 'Number'; position = 6 }
        Assert-Throws { Sync-PassportalLayoutFields -LayoutId 10 -FieldMap (Get-PassportalFieldMapForType printing) } '*must be a RichText or Text*'
        Assert-Equal $migrationFieldTestState.calls.Count 0
    }

    Test-Case 'Unverified layout additions stop the migration' {
        $migrationFieldTestState.failLayout = $true
        Assert-Throws { Sync-PassportalLayoutFields -LayoutId 10 -FieldMap (Get-PassportalFieldMapForType printing) } '*Could not verify all mapped fields*'
    }

    Test-Case 'Coverage reports populated unmapped fields without recording their values' {
        $fields = New-TestFields
        $fields['7'] = @{ name = 'Custom Rack'; value = @{ text = 'Private rack value' } }
        $fields['8'] = @{ name = 'Blank Custom'; value = @{ text = '' } }
        $unmapped = [System.Collections.Generic.List[object]]::new()
        $null = Get-NormalizedPassportalFields -ppFields $fields -fieldMap (Get-PassportalFieldMapForType printing) -passportalId 101 -Doctype printing -UnmappedFields $unmapped
        Assert-Equal $unmapped.Count 1
        Assert-Equal $unmapped[0].FieldLabel 'Custom Rack'
        Assert-Equal $unmapped[0].PassportalId '101'
        Assert-Equal ($unmapped | ConvertTo-Json -Compress).Contains('Private rack value') $false
    }

    Test-Case 'Fields consumed by primary asset properties count as mapped' {
        $fields = New-TestFields
        $fields['9'] = @{ name = 'Email'; value = @{ text = 'support@example.test' } }
        $lookup = New-PassportalFieldLookup $fields
        $used = [System.Collections.Generic.List[object]]::new()
        $unmapped = [System.Collections.Generic.List[object]]::new()
        $props = Get-TopLevelFieldforAsset -data @{ label = 'Printer' } -doctype printing -layoutId 10 -companyId 1 -fieldLookup $lookup -MappedSourceEntries $used
        Assert-Equal $props.PrimaryMail 'support@example.test'
        $null = Get-NormalizedPassportalFields -ppFields $fields -fieldMap (Get-PassportalFieldMapForType printing) -fieldLookup $lookup -MappedSourceEntries $used -UnmappedFields $unmapped
        Assert-Equal $unmapped.Count 0
    }

    Test-Case 'The migration syncs an older layout, writes Notes, and flags unmapped fields' {
        $result = Invoke-TestTransfer -IncludeUnmapped
        Assert-Equal $migrationFieldTestState.created.Count 1
        Assert-Equal ($migrationFieldTestState.created[0].fields | Where-Object label -eq 'Notes').value 'Support &amp; service &lt;team&gt;<br>Office: 123'
        Assert-Equal $migrationFieldTestState.calls.Count 1
        Assert-Equal $result.Unmapped.Count 1
        Assert-Equal $result.Warnings.Count 1
        $report = @(Import-Csv -LiteralPath (Join-Path $testLogs 'unmapped-fields.csv'))
        Assert-Equal $report.Count 1
        Assert-Equal $report[0].FieldLabel 'Custom Rack'
        Assert-Equal (Get-Content -LiteralPath (Join-Path $testLogs 'unmapped-fields.csv') -Raw).Contains('Rack 2') $false
    }

    Test-Case 'The migration respects an existing Text Notes field' {
        $migrationFieldTestState.layout.fields += [pscustomobject]@{ id = 13; label = 'Notes'; field_type = 'Text'; position = 6 }
        $null = Invoke-TestTransfer
        Assert-Equal ($migrationFieldTestState.created[0].fields | Where-Object label -eq 'Notes').value "Support & service <team>`nOffice: 123"
        Assert-Equal ($migrationFieldTestState.layout.fields | Where-Object label -eq 'Notes').field_type 'Text'
    }

    Test-Case 'A clean migration replaces a report from an earlier run' {
        $null = Invoke-TestTransfer -IncludeUnmapped
        $migrationFieldTestState.calls.Clear()
        $result = Invoke-TestTransfer
        Assert-Equal @($result.Unmapped).Count 0
        Assert-Equal $migrationFieldTestState.calls.Count 0
        Assert-Equal @(Import-Csv -LiteralPath (Join-Path $testLogs 'unmapped-fields.csv')).Count 0
    }
} finally {
    $reportPath = Join-Path $testLogs 'unmapped-fields.csv'
    if (Test-Path -LiteralPath $reportPath) { Remove-Item -LiteralPath $reportPath }
    Remove-Item -LiteralPath $testLogs
}
Write-Host "All $passed migration field tests passed."
