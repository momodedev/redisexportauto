AMR 导出 Runbook 前置条件与先决要求（中文）

最小必备清单（10行内）

- 已有 Azure Managed Redis（Enterprise）与目标数据库（default）。
- 目标数据库已启用 RDB 持久化（rdbEnabled=true）。
- 已有 Azure Storage Account 与目标容器（如 daily）。
- Automation Account（testexredis）已启用系统分配托管身份。
- 托管身份具备 Redis 侧 Contributor 或 Owner。
- 托管身份具备存储数据面 Storage Blob Data Contributor 或 Owner。
- Runbook 已发布（Published）。
- SubscriptionId、TenantId、Redis/Storage/Container 参数与目标环境一致。
- 若不传 SasUri，运行时可用托管身份生成容器 SAS。
- 执行后作业状态为 Completed，且容器中可见导出产物。

说明

- 本文仅保留执行 AMR 导出 Runbook 的前置条件与先决要求。
- 已移除 HAR 抓包分析相关内容。

一、目标资源前置条件

- 已存在 Azure Managed Redis（Enterprise）实例与目标数据库。
- 目标数据库已启用 RDB 持久化（rdbEnabled=true）。
- 已存在用于落盘的 Azure Storage Account（Blob）。
- 已存在目标容器（例如 daily），或允许 Runbook 自动创建容器。
- Automation Account 已存在（例如 testexredis），且 Runbook 已创建为 PowerShell 7.2。

二、身份与权限先决要求

- Automation Account 必须启用系统分配托管身份（System-assigned Managed Identity）。
- 托管身份对 Redis 资源至少具备以下之一：
  - Contributor
  - Owner
- 托管身份对 Storage Account（数据面）至少具备以下之一：
  - Storage Blob Data Contributor
  - Storage Blob Data Owner
- 若需要由 Runbook 自动确保计划任务（Schedule），托管身份还需对 Automation 资源具备以下之一：
  - Automation Contributor
  - Contributor
  - Owner

三、网络与访问要求

- Automation 运行环境必须可访问 Azure Resource Manager 端点。
- 必须可访问 Blob 服务端点（https://<storage>.blob.core.windows.net）。
- 若 Storage 启用了网络限制（防火墙/专用网络），需确保：
  - Runbook 生成 SAS 与容器访问链路可达
  - Redis 导出服务可通过 SAS 写入目标容器

四、Runbook 输入参数要求

必填或等效必需参数：

- SubscriptionId
- TenantId（建议显式提供，避免跨租户歧义）
- RedisResourceGroup
- RedisName
- DatabaseName（通常为 default）
- StorageAccountName
- ContainerName
- ApiVersion（当前脚本使用 2026-02-01-preview）

可选参数（但有行为前提）：

- SasUri：
  - 如果不提供，脚本将尝试用托管身份动态生成容器 SAS。
  - 若提供，必须为有效容器级 SAS URI。
- CreateContainerIfMissing：
  - 未启用时，容器不存在会直接失败。
- EnsureHourlySchedule：
  - 启用时会自动创建/绑定每小时计划任务。
- EnforcePreflight：
  - 启用时，任何关键 RBAC 缺失将直接终止执行。

五、SAS 与 Blob 要求

- SAS 必须是容器级（sr=c）并且在执行窗口内不过期。
- 权限需覆盖导出写入所需操作（实践中 rwdl 可用）。
- SAS 可由脚本生成或外部注入，但最终必须是合法 URI。

六、模块与运行时兼容要求

- Automation 运行时应支持 Az.Accounts、Az.Resources、Az.Storage、Az.Automation 相关命令。
- 若 Az.Storage 不支持 AsUserDelegation，脚本会自动回退到兼容方式生成 SAS。
- 脚本已处理不同运行时下 Header 与异步轮询响应结构差异。

七、调度前置条件

- Runbook 需要先处于已发布（Published）状态，才能稳定完成计划任务关联。
- 计划任务创建时间需晚于当前时间（脚本默认预留约 10 分钟缓冲）。

八、执行前检查清单

- Redis 数据库已启用 RDB 持久化。
- Automation 托管身份已开启。
- 托管身份已授予 Redis 控制面角色（Contributor/Owner）。
- 托管身份已授予 Blob 数据面角色（Storage Blob Data Contributor/Owner）。
- Storage 容器已存在或允许自动创建。
- Runbook 已发布，并确认参数默认值与目标环境一致。

九、已验证环境（本次实现）

- SubscriptionId：8d6bd1eb-ae31-4f2c-856a-0f8e47115c4b
- RedisResourceGroup：test_es
- RedisName：testredisautoexport20260723
- DatabaseName：default
- StorageAccountName：vhdawstesting
- ContainerName：daily
- AutomationAccountName：testexredis
- RunbookName：Export-AMR-RDB

十、结果判定标准

- Runbook 作业状态为 Completed。
- 无未处理异常。
- 目标容器中可见导出的 RDB 文件（或对应产物）。
