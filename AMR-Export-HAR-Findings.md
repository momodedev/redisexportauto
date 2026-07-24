AMR Export HAR Findings

Source file: new ms.portal.azure.com.har

Key request that triggers export

- Time: 2026-07-23T10:09:01.580Z
- Method: POST
- Request wrapper endpoint: https://management.azure.com/api/invoke
- ARM path from header x-ms-path-query:
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Cache/redisEnterprise/testredisautoexport20260723/databases/default/export?api-version=2026-02-01-preview
- Request body:
  {"sasUri":"https://vhdawstesting.blob.core.windows.net/daily?sp=rwdl&se=2026-07-23T11:28:41Z&sv=2026-02-06&sr=c&sig=..."}
- Response status: 202 Accepted

Async tracking details returned by export call

- Header azure-asyncoperation:
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/providers/Microsoft.Cache/locations/East%20US%202/operationsStatus/b935b7a9-f374-4f15-9ead-0bbfcfef4682?api-version=2026-02-01-preview
- Header location:
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Cache/redisEnterprise/testredisautoexport20260723/databases/default/operationresults/b935b7a9-f374-4f15-9ead-0bbfcfef4682?api-version=2026-02-01-preview

Observed polling pattern in HAR

- The portal polls operationsStatus repeatedly with GET.
- Observed status values in this capture: InProgress.
- Polling continues until final status should become Succeeded, Failed, or Canceled.

Required inputs inferred from HAR for a working runbook

- SubscriptionId
- RedisResourceGroup
- RedisName
- DatabaseName (default)
- StorageAccountName
- ContainerName
- API version for AMR database export (2026-02-01-preview in this capture)
- Container SAS URI with container scope and enough permissions (portal used sp=rwdl and sr=c)

Automation Account note

- Intended Automation Account from screenshot: testexredis.
- Runbook should use system-assigned managed identity and avoid storing account keys.

Runbook execution process and validation details

Execution order in script

- The script initializes strict runtime behavior with StrictMode Latest and ErrorActionPreference Stop.
- Main entry sequence:
  1. Initialize-AzContextForAutomation
  2. Invoke-PreflightChecks (unless SkipPreflight is set)
  3. Ensure-HourlySchedule (when EnsureHourlySchedule is enabled)
  4. Invoke-ExportOnce

Authentication and subscription context

- The runbook signs in using Automation Account managed identity.
- It validates that the target subscription is visible to that identity.
- It switches to the target subscription context and logs tenant/subscription used for execution.

Preflight checks

- Preflight computes and logs scopes for redis resource, storage account, and automation account.
- It resolves Automation system-assigned managed identity principalId.
- It checks RBAC roles at resource scope and RG fallback scope:
  - Redis: Owner or Contributor
  - Storage: Storage Blob Data Owner or Storage Blob Data Contributor
  - Automation scheduling: Owner, Contributor, or Automation Contributor
- Behavior:
  - Warn-only by default
  - Hard fail when EnforcePreflight is enabled and required RBAC is missing

Schedule handling

- The runbook ensures hourly schedule Export-AMR-RDB-Hourly exists.
- If missing, it creates the schedule with a safe start buffer (+10 minutes UTC).
- It ensures runbook Export-AMR-RDB is linked to that schedule.
- Schedule-related failures are logged as warnings and do not block current export execution.

Export flow

- The runbook validates database persistence state with GET on database resource.
- It requires properties.persistence.rdbEnabled = true.
- It resolves SAS URI in this order:
  - Use input SasUri if provided
  - Otherwise generate container SAS with connected account context
- It submits export POST to:
  /subscriptions/{sub}/resourceGroups/{rg}/providers/Microsoft.Cache/redisEnterprise/{redis}/databases/{db}/export?api-version=2026-02-01-preview
- It accepts 202 or 200 and then polls async status endpoint from azure-asyncoperation header (or location fallback).

SAS generation compatibility protections

- The script detects whether Az.Storage exposes AsUserDelegation.
- If available, it attempts user delegation SAS first.
- If not available or if call fails, it falls back to module-compatible SAS generation.
- It normalizes SAS output formats:
  - Full URI returned directly
  - Token starting with ? appended to container URL
  - Query token containing sig= appended as query string
- It validates final SAS URI format before export call.

Async polling compatibility protections

- The script supports multiple polling response schemas:
  - status
  - properties.status
  - properties.provisioningState
  - provisioningState
  - code-based mapping:
    - OperationSucceeded -> Succeeded
    - OperationFailed -> Failed
    - OperationCanceled -> Canceled
- It retries transient REST errors with exponential backoff, including:
  - 429 and 5xx-like failures
  - timeout or temporary transport faults
  - send-request failures
  - SSL connection establishment failures

Observed debugging timeline and fixes applied

- Initial runtime failures included:
  - Missing AsUserDelegation parameter in Automation Az.Storage runtime
  - StrictMode interpolation issue with variable plus question-mark boundary
  - Header object shape mismatch when reading async headers
  - Poll response schema mismatch (no status field, code/message only)
  - Transient network/SSL transport failures during long polling
  - Missing storage data-plane RBAC for Automation identity
- Fixes were implemented in runbook logic and retry handling to cover these runtime variances.

RBAC remediation applied

- Storage Blob Data Contributor role was granted to Automation managed identity principalId:
  93aed710-de59-4029-ab35-ac47febccf61
- Scope:
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Storage/storageAccounts/vhdawstesting

Final verification outcome

- Runbook was published and executed successfully end-to-end after fixes.
- Verified successful job example:
  b7c43fe1-1a61-4e4e-8378-33ec809aa513
- Final status: Completed
