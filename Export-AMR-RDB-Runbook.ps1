param(
    [Parameter()]
    [string]$SubscriptionId = "8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b",

    [Parameter()]
    [string]$TenantId = "08cc2a62-5116-449e-bed1-98c29bd48de7",

    [Parameter()]
    [string]$RedisResourceGroup = "test_es",

    [Parameter()]
    [string]$RedisName = "testredisautoexport20260723",

    [Parameter()]
    [string]$DatabaseName = "default",

    [Parameter()]
    [string]$StorageAccountName = "vhdawstesting",

    [Parameter()]
    [string]$ContainerName = "daily",

    [Parameter()]
    [string]$ApiVersion = "2026-02-01-preview",

    [Parameter()]
    [int]$SasTtlHours = 4,

    [Parameter()]
    [int]$PollIntervalSeconds = 15,

    [Parameter()]
    [int]$TimeoutMinutes = 90,

    [Parameter()]
    [switch]$CreateContainerIfMissing,

    [Parameter()]
    [string]$SasUri,

    [Parameter()]
    [string]$AutomationAccountResourceGroup = "test_es",

    [Parameter()]
    [string]$AutomationAccountName = "testexredis",

    [Parameter()]
    [string]$RunbookName = "Export-AMR-RDB",

    [Parameter()]
    [string]$HourlyScheduleName = "Export-AMR-RDB-Hourly",

    [Parameter()]
    [switch]$EnsureHourlySchedule = $true,

    [Parameter()]
    [switch]$SkipPreflight,

    [Parameter()]
    [switch]$EnforcePreflight
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [Parameter()][ValidateSet("INFO", "WARN", "ERROR")][string]$Level = "INFO"
    )
    $timestamp = (Get-Date).ToString("s")
    Write-Output "[$timestamp][$Level] $Message"
}

function Mask-QueryString {
    param([Parameter(Mandatory = $true)][string]$Uri)
    try {
        $parsed = [System.Uri]$Uri
        return ($parsed.GetLeftPart([System.UriPartial]::Path) + "?***")
    }
    catch {
        return "***"
    }
}

function Invoke-ArmRestWithRetry {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("GET", "POST")][string]$Method,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter()][string]$Payload,
        [Parameter()][int]$MaxAttempts = 6
    )

    $attempt = 0
    while ($attempt -lt $MaxAttempts) {
        $attempt++
        try {
            if ([string]::IsNullOrWhiteSpace($Payload)) {
                return Invoke-AzRestMethod -Method $Method -Path $Path
            }
            return Invoke-AzRestMethod -Method $Method -Path $Path -Payload $Payload
        }
        catch {
            $msg = $_.Exception.Message
            $isTransient = (
                $msg -match "429" -or
                $msg -match "Too Many Requests" -or
                $msg -match "5\d\d" -or
                $msg -match "tempor" -or
                $msg -match "timeout" -or
                $msg -match "An error occurred while sending the request" -or
                $msg -match "SSL connection could not be established"
            )

            if (-not $isTransient -or $attempt -ge $MaxAttempts) {
                throw
            }

            $delay = [Math]::Min(60, [Math]::Pow(2, $attempt))
            Write-Log -Level "WARN" -Message "Transient ARM error on attempt $attempt. Retrying in $delay seconds."
            Start-Sleep -Seconds $delay
        }
    }
}

function Parse-JsonOrThrow {
    param(
        [Parameter(Mandatory = $true)]$Response,
        [Parameter(Mandatory = $true)][string]$Context
    )

    try {
        return ($Response.Content | ConvertFrom-Json)
    }
    catch {
        throw "Unable to parse JSON from $Context. Raw content: $($Response.Content)"
    }
}

function Ensure-ContainerAndBuildSasUri {
    param(
        [Parameter(Mandatory = $true)][string]$AccountName,
        [Parameter(Mandatory = $true)][string]$Container,
        [Parameter(Mandatory = $true)][int]$Hours,
        [Parameter(Mandatory = $true)][bool]$CreateIfMissing
    )

    $ctx = New-AzStorageContext -StorageAccountName $AccountName -UseConnectedAccount
    $containerObj = Get-AzStorageContainer -Context $ctx -Name $Container -ErrorAction SilentlyContinue

    if (-not $containerObj) {
        if (-not $CreateIfMissing) {
            throw "Container '$Container' does not exist in storage account '$AccountName'. Use -CreateContainerIfMissing to create it."
        }
        Write-Log -Message "Container '$Container' not found. Creating it." | Out-Host
        New-AzStorageContainer -Name $Container -Context $ctx | Out-Null
    }

    $expiryUtc = (Get-Date).ToUniversalTime().AddHours($Hours)
    $sasToken = $null

    # In some Automation sandboxes, Az.Storage is older and does not expose -AsUserDelegation.
    $sasCmd = Get-Command -Name New-AzStorageContainerSASToken -ErrorAction Stop
    $hasAsUserDelegation = $false
    if ($sasCmd.Parameters.ContainsKey("AsUserDelegation")) {
        $hasAsUserDelegation = $true
    }

    if ($hasAsUserDelegation) {
        try {
            Write-Log -Message "Generating container SAS using user delegation." | Out-Host
            $sasToken = New-AzStorageContainerSASToken -Context $ctx -Name $Container -Permission rwdl -ExpiryTime $expiryUtc -AsUserDelegation
        }
        catch {
            Write-Log -Level "WARN" -Message "User delegation SAS generation failed: $($_.Exception.Message). Falling back to module-compatible SAS generation." | Out-Host
        }
    }

    if ([string]::IsNullOrWhiteSpace($sasToken)) {
        try {
            Write-Log -Message "Generating container SAS using module-compatible parameters." | Out-Host
            $sasToken = New-AzStorageContainerSASToken -Context $ctx -Name $Container -Permission rwdl -ExpiryTime $expiryUtc
        }
        catch {
            throw "Unable to generate container SAS token. Ensure Automation identity has required storage permissions and/or update Az.Storage module. Inner error: $($_.Exception.Message)"
        }
    }

    $sasText = ([string]$sasToken).Trim()
    if ([string]::IsNullOrWhiteSpace($sasText)) {
        throw "SAS token command returned an empty value."
    }

    if ($sasText -match '^https?://') {
        return $sasText
    }

    if ($sasText.StartsWith('?')) {
        return "https://$AccountName.blob.core.windows.net/$Container$sasText"
    }

    if ($sasText -match 'sig=') {
        return "https://$AccountName.blob.core.windows.net/${Container}?$sasText"
    }

    throw "SAS token format is not recognized by this runbook. Raw token prefix: $($sasText.Substring(0, [Math]::Min(32, $sasText.Length)))"
}

function Get-HeaderValueInsensitive {
    param(
        [Parameter()]$Headers,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Headers) {
        return $null
    }

    if ($Headers.PSObject.Properties['Keys']) {
        foreach ($k in $Headers.Keys) {
            if ($k -ieq $Name) {
                return [string]$Headers[$k]
            }
        }
        return $null
    }

    foreach ($p in $Headers.PSObject.Properties) {
        if ($p.Name -ieq $Name) {
            return [string]$p.Value
        }
    }

    $headersText = [string]$Headers
    if (-not [string]::IsNullOrWhiteSpace($headersText)) {
        $pattern = "(?im)^" + [Regex]::Escape($Name) + "\s*:\s*(.+)$"
        $m = [Regex]::Match($headersText, $pattern)
        if ($m.Success) {
            return [string]$m.Groups[1].Value.Trim()
        }
    }

    return $null
}

function Get-ContextFieldValue {
    param(
        [AllowNull()]
        [Parameter()]$Object,
        [Parameter(Mandatory = $true)][string]$PrimaryProperty,
        [Parameter()][string]$FallbackProperty
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [string]) {
        return [string]$Object
    }

    $primary = $Object.PSObject.Properties[$PrimaryProperty]
    if ($primary -and $null -ne $primary.Value -and -not [string]::IsNullOrWhiteSpace([string]$primary.Value)) {
        return [string]$primary.Value
    }

    if (-not [string]::IsNullOrWhiteSpace($FallbackProperty)) {
        $fallback = $Object.PSObject.Properties[$FallbackProperty]
        if ($fallback -and $null -ne $fallback.Value -and -not [string]::IsNullOrWhiteSpace([string]$fallback.Value)) {
            return [string]$fallback.Value
        }
    }

    return $null
}

function Get-OptionalPropertyValue {
    param(
        [Parameter()]$Object,
        [Parameter(Mandatory = $true)][string]$PropertyName
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($PropertyName)) {
            return $Object[$PropertyName]
        }
        return $null
    }

    $prop = $Object | Get-Member -Name $PropertyName -MemberType NoteProperty, Property -ErrorAction SilentlyContinue
    if ($prop) {
        return $Object.$PropertyName
    }

    return $null
}

function Initialize-AzContextForAutomation {
    param(
        [Parameter(Mandatory = $true)][string]$TargetSubscriptionId,
        [Parameter()][string]$TargetTenantId
    )

    Disable-AzContextAutosave -Scope Process | Out-Null

    if ([string]::IsNullOrWhiteSpace($TargetTenantId)) {
        $connectContext = (Connect-AzAccount -Identity).Context
    }
    else {
        $connectContext = (Connect-AzAccount -Identity -Tenant $TargetTenantId).Context
    }

    if (-not $connectContext) {
        throw "Managed identity sign-in did not return an Azure context."
    }

    $connectTenantId = Get-ContextFieldValue -Object $connectContext.Tenant -PrimaryProperty "Id" -FallbackProperty "TenantId"
    $connectSubscriptionId = Get-ContextFieldValue -Object $connectContext.Subscription -PrimaryProperty "Id" -FallbackProperty "SubscriptionId"
    Write-Log -Message "Managed identity signed in. Context tenant: $connectTenantId, subscription: $connectSubscriptionId"

    $targetSub = Get-AzSubscription -SubscriptionId $TargetSubscriptionId -ErrorAction SilentlyContinue
    if (-not $targetSub) {
        $subs = Get-AzSubscription -ErrorAction SilentlyContinue
        $visibleSubList = ""
        if ($subs) {
            $visibleSubList = ($subs | ForEach-Object { "$($_.Id) ($($_.Name))" }) -join "; "
        }

        $tenantHint = if ([string]::IsNullOrWhiteSpace($TargetTenantId)) { "(no tenant override provided)" } else { "(tenant override: $TargetTenantId)" }
        throw "Managed identity cannot see subscription '$TargetSubscriptionId' $tenantHint. Grant this Automation Account identity access in that subscription/tenant and retry. Visible subscriptions now: $visibleSubList"
    }

    $ctx = Set-AzContext -SubscriptionId $TargetSubscriptionId -Tenant $targetSub.TenantId -ErrorAction Stop
    $activeTenantId = Get-ContextFieldValue -Object $ctx.Tenant -PrimaryProperty "Id" -FallbackProperty "TenantId"
    $activeSubscriptionId = Get-ContextFieldValue -Object $ctx.Subscription -PrimaryProperty "Id" -FallbackProperty "SubscriptionId"
    Write-Log -Message "Using subscription context: $activeSubscriptionId in tenant $activeTenantId"
}

function Ensure-HourlySchedule {
    param(
        [Parameter(Mandatory = $true)][string]$ResourceGroup,
        [Parameter(Mandatory = $true)][string]$AutomationAccount,
        [Parameter(Mandatory = $true)][string]$ScheduleName,
        [Parameter(Mandatory = $true)][string]$TargetRunbook
    )

    try {
        $existing = Get-AzAutomationSchedule -ResourceGroupName $ResourceGroup -AutomationAccountName $AutomationAccount -Name $ScheduleName -ErrorAction SilentlyContinue
        if (-not $existing) {
            # Automation schedule creation may reject near-immediate start times; keep a safe buffer.
            $startTime = (Get-Date).ToUniversalTime().AddMinutes(10)
            Write-Log -Message "Creating hourly schedule '$ScheduleName' in Automation Account '$AutomationAccount'."
            New-AzAutomationSchedule -ResourceGroupName $ResourceGroup -AutomationAccountName $AutomationAccount -Name $ScheduleName -StartTime $startTime -HourInterval 1 | Out-Null
            $existing = Get-AzAutomationSchedule -ResourceGroupName $ResourceGroup -AutomationAccountName $AutomationAccount -Name $ScheduleName -ErrorAction Stop
        }
        else {
            Write-Log -Message "Hourly schedule '$ScheduleName' already exists."
        }

        $alreadyLinked = $false
        try {
            $links = Get-AzAutomationScheduledRunbook -ResourceGroupName $ResourceGroup -AutomationAccountName $AutomationAccount -RunbookName $TargetRunbook -ErrorAction SilentlyContinue
            if ($links) {
                foreach ($link in $links) {
                    if ($link.ScheduleName -eq $ScheduleName) {
                        $alreadyLinked = $true
                        break
                    }
                }
            }
        }
        catch {
            # Fallback to register attempt if listing links is unavailable.
            $alreadyLinked = $false
        }

        if (-not $alreadyLinked) {
            Write-Log -Message "Linking runbook '$TargetRunbook' to schedule '$ScheduleName'."
            Register-AzAutomationScheduledRunbook -ResourceGroupName $ResourceGroup -AutomationAccountName $AutomationAccount -RunbookName $TargetRunbook -ScheduleName $ScheduleName | Out-Null
        }
        else {
            Write-Log -Message "Runbook '$TargetRunbook' is already linked to '$ScheduleName'."
        }
    }
    catch {
        Write-Log -Level "WARN" -Message "Failed to ensure hourly schedule: $($_.Exception.Message)"
        Write-Log -Level "WARN" -Message "Export execution will continue for this current job."
    }
}

function Get-AutomationIdentityPrincipalId {
    param(
        [Parameter(Mandatory = $true)][string]$ResourceGroup,
        [Parameter(Mandatory = $true)][string]$AutomationAccount
    )

    try {
        $aa = Get-AzAutomationAccount -ResourceGroupName $ResourceGroup -Name $AutomationAccount -ErrorAction Stop
        if ($aa -and $aa.Identity -and $aa.Identity.PrincipalId) {
            return [string]$aa.Identity.PrincipalId
        }
        Write-Log -Level "WARN" -Message "Automation Account '$AutomationAccount' does not show a system-assigned identity principalId."
        return $null
    }
    catch {
        Write-Log -Level "WARN" -Message "Could not read Automation Account identity principalId: $($_.Exception.Message)"
        return $null
    }
}

function Test-PrincipalHasAnyRoleAtScope {
    param(
        [Parameter(Mandatory = $true)][string]$PrincipalId,
        [Parameter(Mandatory = $true)][string]$Scope,
        [Parameter(Mandatory = $true)][string[]]$AcceptedRoleNames
    )

    try {
        $assignments = Get-AzRoleAssignment -ObjectId $PrincipalId -Scope $Scope -ErrorAction Stop
        if (-not $assignments) {
            return $false
        }

        foreach ($a in $assignments) {
            if ($AcceptedRoleNames -contains $a.RoleDefinitionName) {
                return $true
            }
        }
        return $false
    }
    catch {
        Write-Log -Level "WARN" -Message "Could not query role assignments at scope '$Scope': $($_.Exception.Message)"
        return $false
    }
}

function Invoke-PreflightChecks {
    $subScope = "/subscriptions/$SubscriptionId"
    $rgScope = "$subScope/resourceGroups/$RedisResourceGroup"
    $redisScope = "$rgScope/providers/Microsoft.Cache/redisEnterprise/$RedisName"
    $storageScope = "$rgScope/providers/Microsoft.Storage/storageAccounts/$StorageAccountName"
    $automationScope = "/subscriptions/$SubscriptionId/resourceGroups/$AutomationAccountResourceGroup/providers/Microsoft.Automation/automationAccounts/$AutomationAccountName"

    Write-Log -Message "Starting preflight checks."
    Write-Log -Message "Scope(redis): $redisScope"
    Write-Log -Message "Scope(storage): $storageScope"
    Write-Log -Message "Scope(automation): $automationScope"

    $principalId = Get-AutomationIdentityPrincipalId -ResourceGroup $AutomationAccountResourceGroup -AutomationAccount $AutomationAccountName
    if ([string]::IsNullOrWhiteSpace($principalId)) {
        $msg = "Automation Account managed identity principalId is unavailable."
        if ($EnforcePreflight) {
            throw $msg
        }
        Write-Log -Level "WARN" -Message $msg
        return
    }

    Write-Log -Message "Automation Account managed identity principalId: $principalId"

    $redisRoles = @("Owner", "Contributor")
    $storageRoles = @("Storage Blob Data Owner", "Storage Blob Data Contributor")
    $automationRoles = @("Owner", "Contributor", "Automation Contributor")

    $hasRedisRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope $redisScope -AcceptedRoleNames $redisRoles
    if (-not $hasRedisRole) {
        $hasRedisRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope $rgScope -AcceptedRoleNames $redisRoles
    }

    $hasStorageRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope $storageScope -AcceptedRoleNames $storageRoles
    if (-not $hasStorageRole) {
        $hasStorageRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope $rgScope -AcceptedRoleNames $storageRoles
    }

    $hasAutomationRole = $true
    if ($EnsureHourlySchedule) {
        $hasAutomationRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope $automationScope -AcceptedRoleNames $automationRoles
        if (-not $hasAutomationRole) {
            $hasAutomationRole = Test-PrincipalHasAnyRoleAtScope -PrincipalId $principalId -Scope "/subscriptions/$SubscriptionId/resourceGroups/$AutomationAccountResourceGroup" -AcceptedRoleNames $automationRoles
        }
    }

    if ($hasRedisRole) {
        Write-Log -Message "Preflight RBAC(redis): PASS"
    }
    else {
        Write-Log -Level "WARN" -Message "Preflight RBAC(redis): Missing expected role (Contributor/Owner at redis or resource-group scope)."
    }

    if ($hasStorageRole) {
        Write-Log -Message "Preflight RBAC(storage): PASS"
    }
    else {
        Write-Log -Level "WARN" -Message "Preflight RBAC(storage): Missing expected role (Storage Blob Data Contributor/Owner at storage or resource-group scope)."
    }

    if ($EnsureHourlySchedule) {
        if ($hasAutomationRole) {
            Write-Log -Message "Preflight RBAC(automation schedule): PASS"
        }
        else {
            Write-Log -Level "WARN" -Message "Preflight RBAC(automation schedule): Missing expected role (Automation Contributor/Contributor/Owner)."
        }
    }

    if ($EnforcePreflight -and (-not $hasRedisRole -or -not $hasStorageRole -or -not $hasAutomationRole)) {
        throw "Preflight enforcement failed: required RBAC roles are missing. Check warning logs for details."
    }
}

function Invoke-ExportOnce {
    Write-Log -Message "Starting AMR export runbook flow."
    Write-Log -Message "Target redis enterprise: $RedisResourceGroup/$RedisName, database: $DatabaseName"
    Write-Log -Message "Target blob container: $StorageAccountName/$ContainerName"

    $dbPath = "/subscriptions/${SubscriptionId}/resourceGroups/${RedisResourceGroup}/providers/Microsoft.Cache/redisEnterprise/${RedisName}/databases/${DatabaseName}?api-version=${ApiVersion}"
    $dbResponse = Invoke-ArmRestWithRetry -Method GET -Path $dbPath
    $dbJson = Parse-JsonOrThrow -Response $dbResponse -Context "redis database GET"

    if (-not $dbJson.properties.persistence.rdbEnabled) {
        throw "RDB persistence is not enabled on database '$DatabaseName'. Export requires RDB enabled."
    }

    Write-Log -Message "RDB is enabled with frequency '$($dbJson.properties.persistence.rdbFrequency)'."

    if ([string]::IsNullOrWhiteSpace($SasUri)) {
        $sasResult = Ensure-ContainerAndBuildSasUri -AccountName $StorageAccountName -Container $ContainerName -Hours $SasTtlHours -CreateIfMissing:$CreateContainerIfMissing.IsPresent

        # Ensure we keep only the actual SAS URI when helper output includes log lines.
        if ($sasResult -is [System.Array]) {
            $sasCandidate = $sasResult |
                Where-Object { $_ -is [string] -and $_ -match '^https://[^\s]+\?[^\s]+$' } |
                Select-Object -Last 1

            if ([string]::IsNullOrWhiteSpace([string]$sasCandidate)) {
                $sasCandidate = [string]($sasResult | Select-Object -Last 1)
            }

            $SasUri = [string]$sasCandidate
        }
        else {
            $SasUri = [string]$sasResult
        }

        if ([string]::IsNullOrWhiteSpace($SasUri) -or -not ($SasUri -match '^https://[^\s]+\?[^\s]+$')) {
            throw "Generated SAS URI is invalid. Value type: $($sasResult.GetType().FullName)."
        }
    }

    $maskedSas = Mask-QueryString -Uri $SasUri
    Write-Log -Message "Using container SAS URI: $maskedSas"

    $exportPath = "/subscriptions/${SubscriptionId}/resourceGroups/${RedisResourceGroup}/providers/Microsoft.Cache/redisEnterprise/${RedisName}/databases/${DatabaseName}/export?api-version=${ApiVersion}"
    $exportPayload = @{ sasUri = $SasUri } | ConvertTo-Json -Compress

    $exportResponse = Invoke-ArmRestWithRetry -Method POST -Path $exportPath -Payload $exportPayload

    if ($exportResponse.StatusCode -ne 202 -and $exportResponse.StatusCode -ne 200) {
        throw "Unexpected export response status code: $($exportResponse.StatusCode). Content: $($exportResponse.Content)"
    }

    $asyncOpUrl = Get-HeaderValueInsensitive -Headers $exportResponse.Headers -Name "azure-asyncoperation"
    $locationUrl = Get-HeaderValueInsensitive -Headers $exportResponse.Headers -Name "location"

    if ([string]::IsNullOrWhiteSpace($asyncOpUrl) -and [string]::IsNullOrWhiteSpace($locationUrl)) {
        throw "Export request did not return azure-asyncoperation or location header."
    }

    $pollUrl = if (-not [string]::IsNullOrWhiteSpace($asyncOpUrl)) { $asyncOpUrl } else { $locationUrl }
    $pollPath = ([System.Uri]$pollUrl).PathAndQuery

    Write-Log -Message "Export request accepted (HTTP $($exportResponse.StatusCode)). Polling operation status..."

    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-Date) -lt $deadline) {
        $pollResponse = Invoke-ArmRestWithRetry -Method GET -Path $pollPath
        $pollJson = Parse-JsonOrThrow -Response $pollResponse -Context "async operation polling"

        $status = [string](Get-OptionalPropertyValue -Object $pollJson -PropertyName "status")

        if ([string]::IsNullOrWhiteSpace($status)) {
            $inner = Get-OptionalPropertyValue -Object $pollJson -PropertyName "properties"
            $status = [string](Get-OptionalPropertyValue -Object $inner -PropertyName "status")
        }

        if ([string]::IsNullOrWhiteSpace($status)) {
            $inner = Get-OptionalPropertyValue -Object $pollJson -PropertyName "properties"
            $status = [string](Get-OptionalPropertyValue -Object $inner -PropertyName "provisioningState")
        }

        if ([string]::IsNullOrWhiteSpace($status)) {
            $status = [string](Get-OptionalPropertyValue -Object $pollJson -PropertyName "provisioningState")
        }

        if ([string]::IsNullOrWhiteSpace($status)) {
            $pollCode = [string](Get-OptionalPropertyValue -Object $pollJson -PropertyName "code")
            if (-not [string]::IsNullOrWhiteSpace($pollCode)) {
                if ($pollCode -ieq "OperationSucceeded") {
                    $status = "Succeeded"
                }
                elseif ($pollCode -ieq "OperationFailed") {
                    $status = "Failed"
                }
                elseif ($pollCode -ieq "OperationCanceled") {
                    $status = "Canceled"
                }
            }
        }

        if ([string]::IsNullOrWhiteSpace($status)) {
            Write-Log -Level "WARN" -Message "No status field in poll response, continuing. Raw content: $($pollResponse.Content)"
        }
        else {
            Write-Log -Message "Current operation status: $status"
            if ($status -ieq "Succeeded") {
                Write-Log -Message "Export completed successfully."
                return
            }
            if ($status -ieq "Failed" -or $status -ieq "Canceled") {
                throw "Export failed with status '$status'. Response: $($pollResponse.Content)"
            }
        }

        Start-Sleep -Seconds $PollIntervalSeconds
    }

    throw "Timed out after $TimeoutMinutes minutes while waiting for export completion."
}

Initialize-AzContextForAutomation -TargetSubscriptionId $SubscriptionId -TargetTenantId $TenantId

if (-not $SkipPreflight) {
    Invoke-PreflightChecks
}

if ($EnsureHourlySchedule) {
    Ensure-HourlySchedule -ResourceGroup $AutomationAccountResourceGroup -AutomationAccount $AutomationAccountName -ScheduleName $HourlyScheduleName -TargetRunbook $RunbookName
}

Invoke-ExportOnce
