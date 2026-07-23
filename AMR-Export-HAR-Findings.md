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
