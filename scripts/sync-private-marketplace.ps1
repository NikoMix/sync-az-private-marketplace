[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OffersRoot = "offers",

    [Parameter(Mandatory = $false)]
    [string]$PrivateStoreId,

    [Parameter(Mandatory = $false)]
    [string]$RemoveMissing = "false",

    [Parameter(Mandatory = $false)]
    [string]$OverridesFile,

    [Parameter(Mandatory = $false)]
    [string]$OverridesJson,

    [Parameter(Mandatory = $false)]
    [string]$FailOnWarning = "false",

    [Parameter(Mandatory = $false)]
    [string]$DryRun = "false"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function ConvertTo-Bool {
    param(
        [Parameter(Mandatory = $false)]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    switch -Regex ($Value.Trim().ToLowerInvariant()) {
        "^(1|true|yes|y|on)$" { return $true }
        "^(0|false|no|n|off)$" { return $false }
        default {
            throw "Cannot convert '$Value' to boolean."
        }
    }
}

$warningCount = 0

function Write-ActionWarning {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:warningCount += 1
    Write-Host "::warning::$Message"
}

function Normalize-PlanIds {
    param(
        [Parameter(Mandatory = $false)]
        [object]$Value,

        [Parameter(Mandatory = $true)]
        [string]$OfferId,

        [Parameter(Mandatory = $true)]
        [string]$Source
    )

    if ($null -eq $Value) {
        return @()
    }

    $items = @()

    if ($Value -is [string]) {
        $items = @($Value)
    }
    elseif ($Value -is [System.Collections.IEnumerable]) {
        foreach ($entry in $Value) {
            if ($null -eq $entry) {
                continue
            }

            if ($entry -isnot [string]) {
                throw "Offer '$OfferId' in '$Source' contains a non-string plan id."
            }

            $trimmedEntry = $entry.Trim()
            if ($trimmedEntry.Length -gt 0) {
                $items += $trimmedEntry
            }
        }
    }
    else {
        throw "Offer '$OfferId' in '$Source' has invalid plan ids type '$($Value.GetType().FullName)'."
    }

    return @($items | Sort-Object -Unique)
}

function Get-OfferIdFromObject {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Object,

        [Parameter(Mandatory = $true)]
        [string]$FallbackOfferId,

        [Parameter(Mandatory = $true)]
        [string]$Source
    )

    $offerId = $null

    if ($Object.PSObject.Properties.Name -contains "offerId") {
        $offerId = [string]$Object.offerId
    }
    elseif ($Object.PSObject.Properties.Name -contains "uniqueOfferId") {
        $offerId = [string]$Object.uniqueOfferId
    }
    else {
        $offerId = $FallbackOfferId
    }

    if ([string]::IsNullOrWhiteSpace($offerId)) {
        throw "Offer ID could not be resolved from '$Source'."
    }

    return $offerId.Trim()
}

function Get-PlanValueProperty {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Object
    )

    foreach ($name in @("specificPlanIdsLimitation", "planIds", "plans")) {
        if ($Object.PSObject.Properties.Name -contains $name) {
            return $Object.$name
        }
    }

    return $null
}

function Get-OffersFromDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -Path $Path -PathType Container)) {
        throw "Offers root '$Path' does not exist or is not a directory."
    }

    $jsonFiles = @(Get-ChildItem -Path $Path -Filter "*.json" -File)
    if ($jsonFiles.Count -eq 0) {
        Write-ActionWarning "No JSON files were found in '$Path'."
    }

    $map = @{}

    foreach ($file in $jsonFiles) {
        $raw = Get-Content -Path $file.FullName -Raw

        try {
            $obj = $raw | ConvertFrom-Json -Depth 50
        }
        catch {
            throw "Invalid JSON in '$($file.FullName)': $($_.Exception.Message)"
        }

        if ($obj -isnot [pscustomobject]) {
            throw "Offer definition '$($file.FullName)' must be a JSON object."
        }

        $fallbackOfferId = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        $offerId = Get-OfferIdFromObject -Object $obj -FallbackOfferId $fallbackOfferId -Source $file.FullName
        $planValue = Get-PlanValueProperty -Object $obj
        $planIds = Normalize-PlanIds -Value $planValue -OfferId $offerId -Source $file.FullName

        if ($map.ContainsKey($offerId)) {
            throw "Duplicate offer '$offerId' found in '$($map[$offerId].Source)' and '$($file.FullName)'."
        }

        $map[$offerId] = [pscustomobject]@{
            OfferId = $offerId
            PlanIds = $planIds
            Source = $file.FullName
        }
    }

    return $map
}

function Get-OverridesFromSource {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Parsed,

        [Parameter(Mandatory = $true)]
        [string]$Source
    )

    $map = @{}

    foreach ($prop in $Parsed.PSObject.Properties) {
        $offerId = $prop.Name
        $overrideObject = $prop.Value

        if ($overrideObject -isnot [pscustomobject]) {
            throw "Override for offer '$offerId' in '$Source' must be an object."
        }

        $planValue = Get-PlanValueProperty -Object $overrideObject
        $planIds = Normalize-PlanIds -Value $planValue -OfferId $offerId -Source $Source

        $map[$offerId] = [pscustomobject]@{
            OfferId = $offerId
            PlanIds = $planIds
            Source = $Source
        }
    }

    return $map
}

function Read-Overrides {
    param(
        [Parameter(Mandatory = $false)]
        [string]$FilePath,

        [Parameter(Mandatory = $false)]
        [string]$InlineJson
    )

    $all = @{}

    if (-not [string]::IsNullOrWhiteSpace($FilePath)) {
        if (-not (Test-Path -Path $FilePath -PathType Leaf)) {
            throw "Overrides file '$FilePath' does not exist."
        }

        $raw = Get-Content -Path $FilePath -Raw

        try {
            $parsed = $raw | ConvertFrom-Json -Depth 50
        }
        catch {
            throw "Invalid overrides JSON in '$FilePath': $($_.Exception.Message)"
        }

        if ($parsed -isnot [pscustomobject]) {
            throw "Overrides file '$FilePath' must contain a JSON object keyed by offerId."
        }

        $fileOverrides = Get-OverridesFromSource -Parsed $parsed -Source $FilePath
        foreach ($key in $fileOverrides.Keys) {
            $all[$key] = $fileOverrides[$key]
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($InlineJson)) {
        try {
            $inlineParsed = $InlineJson | ConvertFrom-Json -Depth 50
        }
        catch {
            throw "Invalid inline overrides JSON: $($_.Exception.Message)"
        }

        if ($inlineParsed -isnot [pscustomobject]) {
            throw "Inline overrides must be a JSON object keyed by offerId."
        }

        $inlineOverrides = Get-OverridesFromSource -Parsed $inlineParsed -Source "inline-overrides"
        foreach ($key in $inlineOverrides.Keys) {
            $all[$key] = $inlineOverrides[$key]
        }
    }

    return $all
}

function Apply-Overrides {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Offers,

        [Parameter(Mandatory = $true)]
        [hashtable]$Overrides
    )

    foreach ($offerId in $Overrides.Keys) {
        $override = $Overrides[$offerId]

        if ($Offers.ContainsKey($offerId)) {
            Write-Host "Applying override to '$offerId' from '$($override.Source)'."
            $Offers[$offerId].PlanIds = $override.PlanIds
            continue
        }

        Write-ActionWarning "Override defines '$offerId' but no base JSON file exists; treating override as source of truth for this offer."
        $Offers[$offerId] = [pscustomobject]@{
            OfferId = $offerId
            PlanIds = $override.PlanIds
            Source = $override.Source
        }
    }
}

function Ensure-AzModules {
    if (-not (Get-Module -ListAvailable -Name Az.Accounts)) {
        Install-Module -Name Az.Accounts -Scope CurrentUser -Repository PSGallery -Force -AllowClobber
    }

    if (-not (Get-Module -ListAvailable -Name Az.Marketplace)) {
        Install-Module -Name Az.Marketplace -Scope CurrentUser -Repository PSGallery -Force -AllowClobber
    }

    Import-Module Az.Accounts -ErrorAction Stop
    Import-Module Az.Marketplace -ErrorAction Stop
}

function Resolve-PrivateStoreId {
    param(
        [Parameter(Mandatory = $false)]
        [string]$PreferredPrivateStoreId
    )

    if (-not [string]::IsNullOrWhiteSpace($PreferredPrivateStoreId)) {
        return $PreferredPrivateStoreId.Trim()
    }

    $stores = @(Get-AzMarketplacePrivateStore)

    if ($stores.Count -eq 0) {
        throw "No private stores found in the active Azure context."
    }

    if ($stores.Count -gt 1) {
        $ids = @($stores | ForEach-Object { $_.PrivateStoreId }) -join ", "
        throw "Multiple private stores found ($ids). Provide the 'private-store-id' input."
    }

    return [string]$stores[0].PrivateStoreId
}

function Compare-PlanSetsEqual {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$A,

        [Parameter(Mandatory = $true)]
        [string[]]$B
    )

    $sa = @($A | Sort-Object -Unique)
    $sb = @($B | Sort-Object -Unique)

    if ($sa.Count -ne $sb.Count) {
        return $false
    }

    for ($i = 0; $i -lt $sa.Count; $i++) {
        if ($sa[$i] -cne $sb[$i]) {
            return $false
        }
    }

    return $true
}

function Get-CurrentOffersMap {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ResolvedPrivateStoreId
    )

    $result = @{}
    $offers = @(Get-AzMarketplacePrivateStoreOffer -PrivateStoreId $ResolvedPrivateStoreId)

    foreach ($offer in $offers) {
        $id = $null

        if ($null -ne $offer.UniqueOfferId -and -not [string]::IsNullOrWhiteSpace([string]$offer.UniqueOfferId)) {
            $id = [string]$offer.UniqueOfferId
        }
        elseif ($null -ne $offer.Name -and -not [string]::IsNullOrWhiteSpace([string]$offer.Name)) {
            $id = [string]$offer.Name
        }

        if ([string]::IsNullOrWhiteSpace($id)) {
            continue
        }

        $plans = Normalize-PlanIds -Value $offer.SpecificPlanIdsLimitation -OfferId $id -Source "azure-current-state"

        $result[$id] = [pscustomobject]@{
            OfferId = $id
            PlanIds = $plans
        }
    }

    return $result
}

function Set-Outputs {
    param(
        [Parameter(Mandatory = $true)]
        [int]$SyncedCount,

        [Parameter(Mandatory = $true)]
        [int]$RemovedCount,

        [Parameter(Mandatory = $true)]
        [int]$WarningCount
    )

    $outputPath = $env:GITHUB_OUTPUT

    if ([string]::IsNullOrWhiteSpace($outputPath)) {
        return
    }

    Add-Content -Path $outputPath -Value "synced_count=$SyncedCount"
    Add-Content -Path $outputPath -Value "removed_count=$RemovedCount"
    Add-Content -Path $outputPath -Value "warning_count=$WarningCount"
}

$removeMissingFlag = ConvertTo-Bool -Value $RemoveMissing
$failOnWarningFlag = ConvertTo-Bool -Value $FailOnWarning
$dryRunFlag = ConvertTo-Bool -Value $DryRun

Ensure-AzModules

$context = Get-AzContext
if ($null -eq $context) {
    throw "No Azure context found. Run azure/login before this action."
}

$resolvedPrivateStoreId = Resolve-PrivateStoreId -PreferredPrivateStoreId $PrivateStoreId
Write-Host "Using private store '$resolvedPrivateStoreId'."

$desiredOffers = Get-OffersFromDirectory -Path $OffersRoot
$overrides = Read-Overrides -FilePath $OverridesFile -InlineJson $OverridesJson
Apply-Overrides -Offers $desiredOffers -Overrides $overrides

$currentOffers = Get-CurrentOffersMap -ResolvedPrivateStoreId $resolvedPrivateStoreId

$syncedCount = 0
$removedCount = 0

foreach ($offerId in @($desiredOffers.Keys | Sort-Object)) {
    $desired = $desiredOffers[$offerId]

    $existsInAzure = $currentOffers.ContainsKey($offerId)
    $needsUpdate = $true

    if ($existsInAzure) {
        $current = $currentOffers[$offerId]
        $needsUpdate = -not (Compare-PlanSetsEqual -A $desired.PlanIds -B $current.PlanIds)
    }

    if (-not $needsUpdate) {
        Write-Host "Offer '$offerId' is already in sync."
        continue
    }

    $plansForLog = if ($desired.PlanIds.Count -gt 0) { $desired.PlanIds -join ", " } else { "<none>" }

    if ($dryRunFlag) {
        Write-Host "[DryRun] Would upsert offer '$offerId' with plans: $plansForLog"
    }
    else {
        Write-Host "Upserting offer '$offerId' with plans: $plansForLog"
        Set-AzMarketplacePrivateStoreOffer `
            -PrivateStoreId $resolvedPrivateStoreId `
            -OfferId $offerId `
            -SpecificPlanIdsLimitation $desired.PlanIds `
            -ErrorAction Stop | Out-Null
    }

    $syncedCount += 1
}

$extraOffers = @($currentOffers.Keys | Where-Object { -not $desiredOffers.ContainsKey($_) } | Sort-Object)

foreach ($offerId in $extraOffers) {
    if ($removeMissingFlag) {
        if ($dryRunFlag) {
            Write-Host "[DryRun] Would remove offer '$offerId' because it is not defined in '$OffersRoot'."
        }
        else {
            Write-Host "Removing offer '$offerId' because it is not defined in '$OffersRoot'."
            Remove-AzMarketplacePrivateStoreOffer `
                -PrivateStoreId $resolvedPrivateStoreId `
                -OfferId $offerId `
                -ErrorAction Stop
        }

        $removedCount += 1
    }
    else {
        Write-ActionWarning "Offer '$offerId' exists in Azure private marketplace but not in '$OffersRoot'."
    }
}

Set-Outputs -SyncedCount $syncedCount -RemovedCount $removedCount -WarningCount $warningCount

Write-Host "Sync completed. synced=$syncedCount removed=$removedCount warnings=$warningCount"

if ($failOnWarningFlag -and $warningCount -gt 0) {
    throw "Warnings were emitted and 'fail-on-warning' is true."
}
