
$relateresult = omni-relate
$ipamResult = Invoke-OmniIPAMSyncByAssetLayout `
    -IPAddressFieldLabels $IPaddressFieldLabels `
    -HostnameFieldLabels $HostnameFieldLabels `
    -DefaultGatewayFieldLabels $DefaultGatewayFieldLabels `
    -AssetLayouts (get-huduassetlayouts) `
    -CachedAssets $(get-huduassets) 