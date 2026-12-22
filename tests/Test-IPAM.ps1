# Run with: pwsh -NoProfile -File ./tests/Test-IPAM.ps1
# Hudu commands use an in-memory store; no migration or network requests run.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../helpers/ipam.ps1')

function Assert-Equal {
    param($Actual, $Expected)
    if ($Actual -cne $Expected) { throw "Expected '$Expected', got '$Actual'." }
}

function Add-TestCall {
    param([string]$Command, [System.Collections.IDictionary]$Parameters)
    $script:calls.Add([pscustomobject]@{ Command = $Command; Parameters = @{} + $Parameters })
}

function Reset-TestState {
    $script:calls = [System.Collections.Generic.List[object]]::new()
    $script:addresses = @()
    $script:networks = @()
    $script:zones = @()
    $script:vlans = @()
    $script:networkCreationFailures = 0
}

function New-TestAsset {
    param([int]$Id, [int]$CompanyId = 1, [int]$LayoutId = 10, $Value = '10.0.1.12/24', [string]$Gateway)
    $fields = @(
        [pscustomobject]@{ label = 'IP / Mask'; value = $Value }
        [pscustomobject]@{ label = 'Hostname'; value = "asset-$Id.example.test" }
    )
    if ($Gateway) { $fields += [pscustomobject]@{ label = 'Gateway Address'; value = $Gateway } }
    [pscustomobject]@{ id = $Id; company_id = $CompanyId; asset_layout_id = $LayoutId; name = "Asset $Id"; fields = $fields }
}

function New-TestAddress {
    param([int]$CompanyId = 1, [int]$NetworkId = 101, [int]$AssetId = 0, [string]$Status = 'unassigned', [string]$FQDN = '')
    [pscustomobject]@{
        id = 501; company_id = $CompanyId; network_id = $NetworkId; address = '10.0.1.1'
        asset_id = $AssetId; status = $Status; fqdn = $FQDN
        description = 'Existing description'; notes = 'Existing notes'
    }
}

function Get-HuduIPAddresses {
    [CmdletBinding()]
    param([int]$Id, [int]$CompanyId, [int]$NetworkId, [string]$Address)
    Add-TestCall 'Get-HuduIPAddresses' $PSBoundParameters
    if (-not $Id -and -not $Address) { throw 'An IP lookup fetched a full collection.' }
    $script:addresses | Where-Object {
        (-not $Id -or $_.id -eq $Id) -and
        (-not $CompanyId -or $_.company_id -eq $CompanyId) -and
        (-not $NetworkId -or $_.network_id -eq $NetworkId) -and
        (-not $Address -or $_.address -eq $Address)
    }
}

function New-HuduIPAddress {
    [CmdletBinding()]
    param([string]$Address, [int]$CompanyId, [int]$NetworkId, [string]$Status, [string]$FQDN,
        [string]$Description, [string]$Notes, [int]$AssetID, [bool]$SkipDNSValidation)
    Add-TestCall 'New-HuduIPAddress' $PSBoundParameters
    $record = [pscustomobject]@{
        id = 1001 + $script:addresses.Count; company_id = $CompanyId; network_id = $NetworkId
        address = $Address; asset_id = $AssetID; status = $Status; fqdn = $FQDN
        description = $Description; notes = $Notes
    }
    $script:addresses += $record
    $record
}

function Set-HuduIPAddress {
    [CmdletBinding()]
    param([int]$Id, [int]$AssetID, [string]$Status, [string]$FQDN, [bool]$SkipDNSValidation)
    Add-TestCall 'Set-HuduIPAddress' $PSBoundParameters
    for ($i = 0; $i -lt $script:addresses.Count; $i++) {
        if ($script:addresses[$i].id -ne $Id) { continue }
        $properties = @{}
        foreach ($property in $script:addresses[$i].PSObject.Properties) { $properties[$property.Name] = $property.Value }
        if ($PSBoundParameters.ContainsKey('AssetID')) { $properties.asset_id = $AssetID }
        if ($PSBoundParameters.ContainsKey('Status')) { $properties.status = $Status }
        if ($PSBoundParameters.ContainsKey('FQDN')) { $properties.fqdn = $FQDN }
        $script:addresses[$i] = [pscustomobject]$properties
        return $script:addresses[$i]
    }
    throw "Unknown address ID $Id."
}

function Get-HuduNetworks {
    param([int]$CompanyId)
    Add-TestCall 'Get-HuduNetworks' $PSBoundParameters
    $script:networks | Where-Object company_id -eq $CompanyId
}

function New-HuduNetwork {
    param([int]$CompanyId, [string]$Address, [string]$Name, [string]$Description, [int]$NetworkType)
    Add-TestCall 'New-HuduNetwork' $PSBoundParameters
    if ($script:networkCreationFailures -gt 0) { $script:networkCreationFailures--; return $null }
    $record = [pscustomobject]@{ id = 101 + $script:networks.Count; company_id = $CompanyId; address = $Address }
    $script:networks += $record
    $record
}

function Get-HuduVlanZones {
    param([int]$CompanyId)
    $script:zones | Where-Object company_id -eq $CompanyId
}

function New-HuduVLANZone {
    [CmdletBinding()]
    param([string]$Name, [int]$CompanyId,
        # Match HuduAPI's public parameter contract, including singleton ranges.
        [ValidatePattern('^([1-9][0-9]{0,3}-[1-9][0-9]{0,3})(,([1-9][0-9]{0,3}-[1-9][0-9]{0,3}))*$')]
        [string]$VLANIdRanges)
    Add-TestCall 'New-HuduVLANZone' $PSBoundParameters
    $record = [pscustomobject]@{ id = 201 + $script:zones.Count; company_id = $CompanyId; name = $Name; vlan_id_ranges = $VLANIdRanges }
    $script:zones += $record
    $record
}

function Get-HuduVlans {
    param([int]$CompanyId)
    Add-TestCall 'Get-HuduVlans' $PSBoundParameters
    $script:vlans | Where-Object company_id -eq $CompanyId
}

function New-HuduVlan {
    param([int]$CompanyId, [string]$Name, [ValidateRange(4,4094)][int]$VlanId, [int]$VlanZoneId)
    Add-TestCall 'New-HuduVlan' $PSBoundParameters
    $record = [pscustomobject]@{ id = 301 + $script:vlans.Count; company_id = $CompanyId; vlan_id = $VlanId; vlan_zone_id = $VlanZoneId }
    $script:vlans += $record
    $record
}

function Set-HuduVlan {
    param([int]$Id, [int]$VlanZoneId)
    Add-TestCall 'Set-HuduVlan' $PSBoundParameters
    for ($i = 0; $i -lt $script:vlans.Count; $i++) {
        if ($script:vlans[$i].id -ne $Id) { continue }
        $record = $script:vlans[$i]
        $script:vlans[$i] = [pscustomobject]@{
            id = $Id; company_id = $record.company_id; vlan_id = $record.vlan_id; vlan_zone_id = $VlanZoneId
        }
        return $script:vlans[$i]
    }
    throw "Unknown VLAN ID $Id."
}

function Set-HuduVlanZone {
    [CmdletBinding()]
    param([int]$Id, [string]$VlanIdRanges)
    Add-TestCall 'Set-HuduVlanZone' $PSBoundParameters
    $zone = $script:zones | Where-Object id -eq $Id | Select-Object -First 1
    if (-not $zone) { throw "Unknown VLAN zone ID $Id." }
    $zone.vlan_id_ranges = $VlanIdRanges
    $zone
}

function Get-HuduAssets {
    [CmdletBinding()]
    param([int]$AssetLayoutId, [int]$CompanyId)
    throw 'Migration IPAM must not expand its asset cache with tenant assets.'
}

function Get-HuduAssetLayouts {
    [CmdletBinding()]
    param([int]$LayoutId)
    Add-TestCall 'Get-HuduAssetLayouts' $PSBoundParameters
    if ($LayoutId) { throw 'Migration IPAM must not hydrate layouts outside its cache.' }
    [pscustomobject]@{ id = 999; name = 'Excluded layout'; fields = @([pscustomobject]@{ label = 'IP' }) }
}

function omni-relate { 'Relationships processed' }

$script:passed = 0
function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    Reset-TestState
    & $Action
    $script:passed++
    Write-Host "PASS: $Name"
}

Test-Case 'Dotted text netmasks remain attached to one host' {
    foreach ($text in @(
        '10.0.1.12 255.255.255.0'
        '10.0.1.12/255.255.255.0'
        '10.0.1.12 / 255.255.255.0'
        'eth0: 10.0.1.12 netmask 255.255.255.0 vlan 10'
        '10.0.1.12, Subnet Mask: 255.255.255.0'
    )) {
        $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue $text -DeferDefaultPrefix)
        Assert-Equal $interfaces.Count 1
        Assert-Equal $interfaces[0].IP '10.0.1.12'
        Assert-Equal $interfaces[0].Prefix 24
        Assert-Equal $interfaces[0].Netmask '255.255.255.0'
    }
}

Test-Case 'Mixed IP lists, CIDRs and masks retain all host observations' {
    $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue '10.0.1.12 255.255.255.0; 10.0.2.12/25; 10.0.3.12 192.168.3.13')
    Assert-Equal (($interfaces.IP | Sort-Object) -join ',') '10.0.1.12,10.0.2.12,10.0.3.12,192.168.3.13'
    Assert-Equal ($interfaces | Where-Object IP -eq '10.0.2.12').Prefix 25
}

Test-Case 'Invalid masks are rejected without creating mask hosts' {
    foreach ($text in @('10.0.1.12 255.0.255.0', '10.0.1.12 / 192.168.0.1', '10.0.1.12/33')) {
        Assert-Equal @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue $text -WarningAction SilentlyContinue).Count 0
    }
}

Test-Case 'JSON and object interfaces preserve masks and VLANs' {
    $json = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue '[{"ip":"10.0.1.12","netmask":"255.255.254.0","vlan_id":10}]')
    Assert-Equal $json.Count 1
    Assert-Equal $json[0].Prefix 23
    Assert-Equal $json[0].VlanId 10
    $objects = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue @(
        @{ address = '10.0.2.12/25'; vlan_id = 20 }
        @{ ip = '10.0.3.12'; mask = 24 }
    ))
    Assert-Equal $objects.Count 2
    Assert-Equal $objects[0].Prefix 25
    Assert-Equal $objects[1].Prefix 24
}

Test-Case 'Singleton and mixed VLAN ranges bind to zone creation' {
    Assert-Equal (Compress-IntsToRanges -Ints @(10)) '10-10'
    $ranges = Compress-IntsToRanges -Ints @(21, 10, 20, 10, 0, 4095)
    Assert-Equal $ranges '10-10,20-21'
    Assert-Equal (Compress-IntsToRanges -Ints @(0, 4095)) $null
    $zone = Ensure-HuduVlanZone -CompanyId 1 -ZoneName 'Imported VLANs' -Ranges $ranges
    Assert-Equal $zone.vlan_id_ranges $ranges
}

Test-Case 'Wrap-up processes only migrated assets and discovers gateway aliases' {
    $CreatedAssets = @(
        @{ HuduAsset = (New-TestAsset -Id 11 -Value '10.0.1.12 255.255.255.0' -Gateway '10.0.1.1') }
        @{ HuduAsset = (New-TestAsset -Id 22 -CompanyId 2 -LayoutId 20 -Value '10.2.1.12/24') }
        @{ HuduAsset = $null }
    )
    . (Join-Path $PSScriptRoot '../jobs/wrap-up.ps1')
    Assert-Equal @($ipamResult).Count 2
    Assert-Equal $script:addresses.Count 3
    Assert-Equal (($script:addresses | ForEach-Object address | Sort-Object) -join ',') '10.0.1.1,10.0.1.12,10.2.1.12'
    Assert-Equal ($script:addresses | Where-Object address -eq '10.0.1.12').asset_id 11
    Assert-Equal ($script:addresses | Where-Object address -eq '10.2.1.12').asset_id 22
    Assert-Equal ($script:addresses | Where-Object address -eq '10.0.1.1').status 'unassigned'
    Assert-Equal (@($script:networks | ForEach-Object address) -contains '255.255.255.0/32') $false
    Assert-Equal @($script:calls | Where-Object Command -eq 'Get-HuduAssetLayouts').Count 1
}

Test-Case 'Empty wrap-up migration cache creates no IPAM records' {
    $CreatedAssets = @()
    . (Join-Path $PSScriptRoot '../jobs/wrap-up.ps1')
    Assert-Equal @($ipamResult).Count 0
    Assert-Equal @($script:calls | Where-Object Command -like 'New-*').Count 0
}

Test-Case 'Null cache and empty company scope never fall back to tenant discovery' {
    $result = @(Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets $null)
    Assert-Equal $result.Count 0
    $result = @(Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -AllowedCompanyId @())
    Assert-Equal $result.Count 0
    Assert-Equal $script:calls.Count 0
}

Test-Case 'Explicit company scope filters a mixed migration cache' {
    $assets = @((New-TestAsset -Id 11), (New-TestAsset -Id 22 -CompanyId 2 -Value '10.2.1.12/24'))
    $result = @(Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets $assets -AllowedCompanyId @(1))
    Assert-Equal $result.Count 1
    Assert-Equal $script:addresses.Count 1
    Assert-Equal $script:addresses[0].company_id 1
}

Test-Case 'Structured interface import creates zones with isolated VLANs' {
    $asset = New-TestAsset -Id 11 -Value '[{"ip":"10.0.1.12","mask":24,"vlan_id":10},{"ip":"10.0.2.12","mask":24,"vlan_id":20},{"ip":"10.0.2.13","mask":24,"vlan_id":21}]'
    $null = Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets @($asset)
    Assert-Equal $script:zones.Count 1
    Assert-Equal $script:zones[0].vlan_id_ranges '10-10,20-21'
    Assert-Equal $script:vlans.Count 3
}

Test-Case 'Existing IP lookup supplies company and address filters' {
    $script:addresses = @((New-TestAddress))
    $null = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1'
    Assert-Equal $script:calls.Count 1
    Assert-Equal $script:calls[0].Parameters.CompanyId 1
    Assert-Equal $script:calls[0].Parameters.ContainsKey('NetworkId') $false
    Assert-Equal $script:calls[0].Parameters.Address '10.0.1.1'
}

Test-Case 'Same address in another company is left alone' {
    $otherRecord = New-TestAddress -CompanyId 2
    $script:addresses = @($otherRecord)
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned
    Assert-Equal $script:addresses.Count 2
    Assert-Equal $otherRecord.asset_id 0
    Assert-Equal $result.company_id 1
    Assert-Equal $result.asset_id 11
}

Test-Case 'Differing inferred networks still reconcile the existing company address' {
    $script:addresses = @((New-TestAddress -NetworkId 102))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned
    Assert-Equal $script:addresses.Count 1
    Assert-Equal $result.network_id 102
    Assert-Equal $result.asset_id 11
    Assert-Equal $result.status 'assigned'
    Assert-Equal @($script:calls | Where-Object Command -eq 'New-HuduIPAddress').Count 0
}

Test-Case 'Existing unassigned IP receives its missing asset, status and hostname' {
    $script:addresses = @((New-TestAddress))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned -FQDN 'router.example.test'
    Assert-Equal $result.asset_id 11
    Assert-Equal $result.status 'assigned'
    Assert-Equal $result.fqdn 'router.example.test'
    Assert-Equal $result.description 'Existing description'
    Assert-Equal $result.notes 'Existing notes'
    Assert-Equal @($script:calls | Where-Object Command -eq 'New-HuduIPAddress').Count 0
    Assert-Equal @($script:calls | Where-Object Command -eq 'Set-HuduIPAddress').Count 1
}

Test-Case 'Matching asset assignment still reconciles an unassigned status' {
    $script:addresses = @((New-TestAddress -AssetId 11))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned
    Assert-Equal $result.status 'assigned'
    $update = @($script:calls | Where-Object Command -eq 'Set-HuduIPAddress')
    Assert-Equal $update.Count 1
    Assert-Equal $update[0].Parameters.ContainsKey('AssetID') $false
}

Test-Case 'Gateway-only observations cannot downgrade an assigned IP' {
    $script:addresses = @((New-TestAddress -AssetId 11 -Status assigned -FQDN 'router.example.test'))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -Status unassigned
    Assert-Equal $result.asset_id 11
    Assert-Equal $result.status 'assigned'
    Assert-Equal @($script:calls | Where-Object Command -eq 'Set-HuduIPAddress').Count 0
}

Test-Case 'Existing owners, hostnames and established states are preserved' {
    $script:addresses = @((New-TestAddress -AssetId 99 -Status assigned -FQDN 'existing.example.test'))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned -FQDN 'requested.example.test'
    Assert-Equal $result.asset_id 99
    Assert-Equal $result.fqdn 'existing.example.test'
    Assert-Equal @($script:calls | Where-Object Command -eq 'Set-HuduIPAddress').Count 0
    $script:addresses = @((New-TestAddress -Status reserved -FQDN 'reserved.example.test'))
    $result = Ensure-HuduIPAddress -CompanyId 1 -NetworkId 101 -Address '10.0.1.1' -AssetId 11 -Status assigned -FQDN 'requested.example.test'
    Assert-Equal $result.asset_id 11
    Assert-Equal $result.status 'reserved'
    Assert-Equal $result.fqdn 'reserved.example.test'
}

Test-Case 'Gateway assignment works across layout ordering and reruns' {
    foreach ($workstationLayout in @(10, 20)) {
        Reset-TestState
        $assets = @(
            (New-TestAsset -Id 11 -LayoutId $workstationLayout -Gateway '10.0.1.1')
            (New-TestAsset -Id 22 -LayoutId (30 - $workstationLayout) -Value '10.0.1.1/24')
        )
        $syncParams = @{
            IPAddressFieldLabels = $IPaddressFieldLabels
            DefaultGatewayFieldLabels = $gatewayFieldLabels
            CachedAssets = $assets
        }
        $null = Invoke-OmniIPAMSyncByAssetLayout @syncParams
        Assert-Equal $script:addresses.Count 2
        $gateway = $script:addresses | Where-Object address -eq '10.0.1.1'
        Assert-Equal $gateway.asset_id 22
        Assert-Equal $gateway.status 'assigned'
        Assert-Equal $gateway.fqdn 'asset-22.example.test'
        $script:calls.Clear()
        $null = Invoke-OmniIPAMSyncByAssetLayout @syncParams
        Assert-Equal @($script:calls | Where-Object Command -match '^(New|Set)-').Count 0
    }
}

Test-Case 'Text interface records keep their own VLANs and masks' {
    foreach ($separator in @('; ', [string][char]10, [Environment]::NewLine)) {
        $text = 'eth0: 10.0.1.12 255.255.255.0 vlan 10' + $separator + 'eth1: 10.0.2.12/25 vlan 20'
        $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue $text -DeferDefaultPrefix)
        Assert-Equal $interfaces.Count 2
        Assert-Equal $interfaces[0].VlanId 10
        Assert-Equal $interfaces[0].Prefix 24
        Assert-Equal $interfaces[1].VlanId 20
        Assert-Equal $interfaces[1].Prefix 25
    }
    $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue 'eth0: 10.0.1.12/24; eth1: 10.0.2.12/24 vlan 20')
    Assert-Equal $interfaces[0].VlanId $null
    Assert-Equal $interfaces[1].VlanId 20
    $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue 'vlan 10 eth0: 10.0.1.12/24; vlan 20 eth1: 10.0.1.12/24')
    Assert-Equal $interfaces.Count 2
    Assert-Equal $interfaces[0].VlanId 10
    Assert-Equal $interfaces[1].VlanId 20
    $interfaces = @(Convert-HuduIPAMAddressFieldToInterfaces -AddressValue '10.0.1.12; Subnet Mask: 255.255.255.0')
    Assert-Equal $interfaces.Count 1
    Assert-Equal $interfaces[0].Prefix 24
}

Test-Case 'Text interface import creates every observed VLAN' {
    $asset = New-TestAsset -Id 11 -Value 'eth0: 10.0.1.12/24 vlan 10; eth1: 10.0.2.12/24 vlan 20'
    $null = Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets @($asset)
    Assert-Equal $script:addresses.Count 2
    Assert-Equal (($script:vlans.vlan_id | Sort-Object) -join ',') '10,20'
    Assert-Equal $script:zones[0].vlan_id_ranges '10-10,20-20'
}

Test-Case 'Network cache preserves CIDR equivalence and company boundaries' {
    $script:networks = @(
        [pscustomobject]@{ id = 501; company_id = 1; address = '10.0.1.123/24' }
        [pscustomobject]@{ id = 502; company_id = 1; address = '10.0.0.0/16' }
        [pscustomobject]@{ id = 503; company_id = 1; address = 'invalid-network' }
    )
    $cache = @{}
    $existing = Ensure-HuduNetwork -CompanyId 1 -Address '10.0.1.0/24' -NetworkCache $cache
    Assert-Equal $existing.id 501
    $created = Ensure-HuduNetwork -CompanyId 1 -Address '10.0.2.0/24' -NetworkCache $cache
    $reused = Ensure-HuduNetwork -CompanyId 1 -Address '10.0.2.128/24' -NetworkCache $cache
    Assert-Equal $reused.id $created.id
    $otherCompany = Ensure-HuduNetwork -CompanyId 2 -Address '10.0.2.0/24' -NetworkCache $cache
    Assert-Equal $otherCompany.company_id 2
    Assert-Equal ($otherCompany.id -ne $created.id) $true
    Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduNetworks' -and $_.Parameters.CompanyId -eq 1 }).Count 1
    Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduNetworks' -and $_.Parameters.CompanyId -eq 2 }).Count 1
    Assert-Equal @($script:calls | Where-Object Command -eq 'New-HuduNetwork').Count 2
}

Test-Case 'Failed network creations are not cached as successful' {
    $script:networkCreationFailures = 1
    $cache = @{}
    $first = Ensure-HuduNetwork -CompanyId 1 -Address '198.51.100.7/32' -NetworkCache $cache
    Assert-Equal $first $null
    $second = Ensure-HuduNetwork -CompanyId 1 -Address '198.51.100.7/32' -NetworkCache $cache
    Assert-Equal $second.address '198.51.100.7/32'
    $third = Ensure-HuduNetwork -CompanyId 1 -Address '198.51.100.7/32' -NetworkCache $cache
    Assert-Equal $third.id $second.id
    Assert-Equal @($script:calls | Where-Object Command -eq 'Get-HuduNetworks').Count 1
    Assert-Equal @($script:calls | Where-Object Command -eq 'New-HuduNetwork').Count 2
}

Test-Case 'VLAN cache remembers creations and zone updates per company' {
    $script:vlans = @([pscustomobject]@{ id = 501; company_id = 1; vlan_id = 20; vlan_zone_id = $null })
    $cache = @{}
    $created = Ensure-HuduVlan -CompanyId 1 -VlanId 10 -ZoneId 201 -VlanCache $cache
    $reused = Ensure-HuduVlan -CompanyId 1 -VlanId 10 -ZoneId 201 -VlanCache $cache
    Assert-Equal $reused.id $created.id
    $updated = Ensure-HuduVlan -CompanyId 1 -VlanId 20 -ZoneId 201 -VlanCache $cache
    $reused = Ensure-HuduVlan -CompanyId 1 -VlanId 20 -ZoneId 201 -VlanCache $cache
    Assert-Equal $updated.vlan_zone_id 201
    Assert-Equal $reused.vlan_zone_id 201
    $otherCompany = Ensure-HuduVlan -CompanyId 2 -VlanId 10 -ZoneId 202 -VlanCache $cache
    Assert-Equal $otherCompany.company_id 2
    Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduVlans' -and $_.Parameters.CompanyId -eq 1 }).Count 1
    Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduVlans' -and $_.Parameters.CompanyId -eq 2 }).Count 1
    Assert-Equal @($script:calls | Where-Object Command -eq 'New-HuduVlan').Count 2
    Assert-Equal @($script:calls | Where-Object Command -eq 'Set-HuduVlan').Count 1
}

Test-Case 'A sync reads networks and VLANs once per company across layouts' {
    $assets = @(
        (New-TestAsset -Id 11 -LayoutId 10 -Value '[{"ip":"198.51.100.7","mask":32,"vlan_id":10},{"ip":"198.51.100.8","mask":32,"vlan_id":20}]')
        (New-TestAsset -Id 22 -LayoutId 20 -Value '[{"ip":"198.51.100.7","mask":32,"vlan_id":10},{"ip":"198.51.100.9","mask":32,"vlan_id":30}]')
        (New-TestAsset -Id 33 -CompanyId 2 -LayoutId 20 -Value '[{"ip":"198.51.100.7","mask":32,"vlan_id":10}]')
    )
    for ($run = 1; $run -le 2; $run++) {
        $script:calls.Clear()
        $null = Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets $assets
        foreach ($companyId in @(1, 2)) {
            Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduNetworks' -and $_.Parameters.CompanyId -eq $companyId }).Count 1
            Assert-Equal @($script:calls | Where-Object { $_.Command -eq 'Get-HuduVlans' -and $_.Parameters.CompanyId -eq $companyId }).Count 1
        }
        Assert-Equal $script:networks.Count 4
        Assert-Equal $script:vlans.Count 4
        Assert-Equal ($script:zones | Where-Object company_id -eq 1).vlan_id_ranges '10-10,20-20,30-30'
        if ($run -eq 2) {
            Assert-Equal @($script:calls | Where-Object Command -match '^(New|Set)-').Count 0
        }
    }
}

Test-Case 'Subnet voting uses a peer that reported the winning prefix' {
    $observations = @(
        [pscustomobject]@{ IP = '10.0.0.10'; ObservedMasks = @(24); Gateways = @() }
        [pscustomobject]@{ IP = '10.0.0.150'; ObservedMasks = @(25); Gateways = @() }
        [pscustomobject]@{ IP = '10.0.0.160'; ObservedMasks = @(25); Gateways = @() }
    )
    $cidrs = @(Guess-NetworksFromObservations -Observations $observations)
    Assert-Equal (($cidrs | Sort-Object) -join ',') '10.0.0.0/24,10.0.0.128/25'
    $networks = @($cidrs | ForEach-Object { [pscustomobject]@{ id = 1; company_id = 1; address = $_ } })
    $index = @(Build-NetworkIndex -Networks $networks)
    Assert-Equal (Find-NetworkForIp -Ip '10.0.0.10' -NetworkIndex $index -CompanyId 1).address '10.0.0.0/24'
}

Test-Case 'Unsupported VLAN IDs are skipped before client parameter binding' {
    $asset = New-TestAsset -Id 11 -Value '[{"ip":"10.0.1.11","mask":24,"vlan_id":1},{"ip":"10.0.1.12","mask":24,"vlan_id":2},{"ip":"10.0.1.13","mask":24,"vlan_id":3},{"ip":"10.0.1.14","mask":24,"vlan_id":4}]'
    $rejectedWarnings = @(Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -CachedAssets @($asset) 3>&1 |
        Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
    Assert-Equal $rejectedWarnings.Count 3
    Assert-Equal $script:vlans.Count 1
    Assert-Equal $script:vlans[0].vlan_id 4
    Assert-Equal $script:zones[0].vlan_id_ranges '4-4'
}

Write-Host "All $script:passed IPAM tests passed."
