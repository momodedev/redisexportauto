AMR 导出 HAR 分析结论

源文件：new ms.portal.azure.com.har

触发导出的关键请求

- 时间：2026-07-23T10:09:01.580Z
- 方法：POST
- 请求封装端点：https://management.azure.com/api/invoke
- 来自请求头 x-ms-path-query 的 ARM 路径：
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Cache/redisEnterprise/testredisautoexport20260723/databases/default/export?api-version=2026-02-01-preview
- 请求体：
  {"sasUri":"https://vhdawstesting.blob.core.windows.net/daily?sp=rwdl&se=2026-07-23T11:28:41Z&sv=2026-02-06&sr=c&sig=..."}
- 响应状态：202 Accepted

导出调用返回的异步跟踪信息

- Header azure-asyncoperation：
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/providers/Microsoft.Cache/locations/East%20US%202/operationsStatus/b935b7a9-f374-4f15-9ead-0bbfcfef4682?api-version=2026-02-01-preview
- Header location：
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Cache/redisEnterprise/testredisautoexport20260723/databases/default/operationresults/b935b7a9-f374-4f15-9ead-0bbfcfef4682?api-version=2026-02-01-preview

HAR 中观察到的轮询模式

- 门户会对 operationsStatus 端点反复发起 GET 轮询。
- 本次抓包中观察到的状态值：InProgress。
- 轮询会持续进行，直到最终状态变为 Succeeded、Failed 或 Canceled。

根据 HAR 推断的可用 Runbook 必需输入

- SubscriptionId
- RedisResourceGroup
- RedisName
- DatabaseName（default）
- StorageAccountName
- ContainerName
- AMR 数据库导出的 API 版本（本次抓包为 2026-02-01-preview）
- 具有容器级作用域且权限充足的容器 SAS URI（门户示例使用 sp=rwdl 且 sr=c）

Automation Account 说明

- 截图中对应的目标 Automation Account：testexredis。
- Runbook 应使用系统分配托管身份，避免存储账号密钥。

Runbook 执行过程与验证细节

脚本执行顺序

- 脚本先设置严格运行模式：StrictMode Latest 与 ErrorActionPreference Stop。
- 主流程入口顺序：
  1. Initialize-AzContextForAutomation
  2. Invoke-PreflightChecks（除非设置了 SkipPreflight）
  3. Ensure-HourlySchedule（当 EnsureHourlySchedule 启用时）
  4. Invoke-ExportOnce

认证与订阅上下文

- Runbook 使用 Automation Account 的托管身份登录。
- 会校验该身份是否可见目标订阅。
- 随后切换到目标订阅上下文，并记录执行使用的租户与订阅信息。

预检查（Preflight）

- 预检查会计算并记录 redis 资源、存储账户、automation 账户的作用域。
- 解析 Automation 系统分配托管身份的 principalId。
- 在资源级与资源组回退级检查 RBAC 角色：
  - Redis：Owner 或 Contributor
  - Storage：Storage Blob Data Owner 或 Storage Blob Data Contributor
  - Automation 调度：Owner、Contributor 或 Automation Contributor
- 行为策略：
  - 默认仅告警
  - 当启用 EnforcePreflight 且缺少必要 RBAC 时，直接失败

调度处理

- Runbook 会确保每小时计划 Export-AMR-RDB-Hourly 存在。
- 若不存在，则以安全缓冲时间（UTC 当前时间 +10 分钟）创建计划。
- 确保 runbook Export-AMR-RDB 已关联到该计划。
- 调度相关失败只记录告警，不阻断当前导出执行。

导出流程

- Runbook 先通过 GET 查询数据库资源，校验持久化状态。
- 要求 properties.persistence.rdbEnabled = true。
- SAS URI 解析顺序：
  - 若输入提供 SasUri，则直接使用
  - 否则使用当前连接身份上下文生成容器 SAS
- 导出 POST 提交到：
  /subscriptions/{sub}/resourceGroups/{rg}/providers/Microsoft.Cache/redisEnterprise/{redis}/databases/{db}/export?api-version=2026-02-01-preview
- 接受 202 或 200，并根据 azure-asyncoperation 头（或 location 回退）轮询异步状态。

SAS 生成兼容性保护

- 脚本会检测 Az.Storage 是否支持 AsUserDelegation 参数。
- 若支持，优先尝试用户委托 SAS。
- 若不支持或调用失败，则回退到模块兼容的 SAS 生成方式。
- 对不同 SAS 返回格式进行归一化：
  - 直接返回完整 URI
  - 以 ? 开头的 token 拼接到容器 URL
  - 含 sig= 的查询串按 query 方式拼接
- 在导出调用前验证最终 SAS URI 格式。

异步轮询兼容性保护

- 脚本支持多种轮询响应 schema：
  - status
  - properties.status
  - properties.provisioningState
  - provisioningState
  - 基于 code 的映射：
    - OperationSucceeded -> Succeeded
    - OperationFailed -> Failed
    - OperationCanceled -> Canceled
- 对瞬时 REST 错误使用指数退避重试，包括：
  - 429 与 5xx 类错误
  - timeout 或临时传输异常
  - send-request 发送失败
  - SSL 连接建立失败

调试过程中的问题与修复

- 初始运行时问题包括：
  - Automation Az.Storage 运行时缺少 AsUserDelegation 参数
  - StrictMode 下变量与问号边界插值问题
  - 读取异步头时的对象结构不一致
  - 轮询响应 schema 不一致（仅有 code/message，无 status）
  - 长轮询期间瞬时网络/SSL 传输失败
  - Automation 身份缺少存储数据面 RBAC
- 已在 Runbook 逻辑和重试处理中加入修复，覆盖这些运行时差异。

已执行的 RBAC 修复

- 已向 Automation 托管身份 principalId 授予 Storage Blob Data Contributor：
  93aed710-de59-4029-ab35-ac47febccf61
- 作用域：
  /subscriptions/8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b/resourceGroups/test_es/providers/Microsoft.Storage/storageAccounts/vhdawstesting

最终验证结果

- 修复后 Runbook 已成功发布并端到端执行完成。
- 成功作业示例：
  b7c43fe1-1a61-4e4e-8378-33ec809aa513
- 最终状态：Completed
