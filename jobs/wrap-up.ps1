
$relateresult = omni-relate
$ipamResult = Invoke-OmniIPAMSyncByAssetLayout `
    -IPAddressFieldLabels $IPaddressFieldLabels `
    -HostnameFieldLabels $HostnameFieldLabels `
    -DefaultGatewayFieldLabels $gatewayFieldLabels `
    -AssetLayouts (get-huduassetlayouts) `
    -CachedAssets $(get-huduassets) 