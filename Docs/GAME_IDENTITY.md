# 游戏身份与进程身份（v0.3.3）

## 分离原则

`ProcessIdentity` 继续描述“正在运行的进程”：PID、启动微秒、名称、可执行路径、Bundle ID、版本、环境。它是采集目标与写入过滤的依据，PID 变化就是新实例。

`GameIdentity` 描述“这是哪款游戏”，不随 PID、进程显示名、Bottle 搬家变化：

- `key`：稳定标识；
- `displayName`：用户可读名称（自动识别只给 EXE 词干，用户确认后可改）；
- `platform`、`windowsExecutable`、`nativeBundleID`、`nativeExecutablePath`；
- `crossoverAppName/Version`、`bottleName/Path`；
- `graphicsBackend`、`gameVersion`；
- `source`（wineExecutable / nativeBundle / userConfirmed / unresolved）；
- `confidence`（verified / inferred / userConfirmed / unknown）；
- `confirmedByUser`、`evidence`。

`SessionRecord.gameIdentity` 是可选字段，旧库解码为 nil，历史条目回退显示旧进程名，不改写旧记录。

## 稳定 key 规则

- Wine：`wine:<bottle 名小写>:<Windows EXE 路径小写>`；
- 原生：`mac:<bundleID 或可执行路径>`。

不含 PID、启动时间、Bottle 绝对路径、图形后端。因此：

- 同一 Bottle、同一 EXE、PID 改变 → key 不变；
- 同一 Bottle 被移动到别的磁盘 → key 不变；
- 同名 EXE 安装在两个 Bottle → key 不同，不会合并；
- 图形后端切换只改 `graphicsBackend`，不改 key。

## 解析优先级

`GameIdentityResolver.preferredExecutable`：

1. 非临时路径中与进程名同名的 `.exe`；
2. 非临时路径中位于 `/drive_c/` 的最后一个 `.exe`；
3. 非临时路径的最后一个 `.exe`；
4. 兜底：同名候选或最后一个候选。

`winetemp-*` 路径被视为临时启动副本，不能进入 key。

这一点来自真实运行：CrossOver 25.1.1 的《原神》进程在 `proc_pidpath` 上显示为
`.../T/winetemp-…/ZFGameBrowser.exe`，而 `KERN_PROCARGS2` 的 argv 含
`A:\Genshin Impact Game\YuanShen.exe`。修复前 key 会带上随机 `winetemp` 目录，每次启动都变；修复后为：

```
wine:yuanshen:a:\genshin impact game\yuanshen.exe
```

显示名为 `YuanShen`，Bottle `yuanshen`，后端 `d3dmetal`，置信度 `inferred`；用户可在界面确认名称为“原神”，确认只改显示名与置信度，不改 key。

## 系统探测

- `ProcessLaunchProbe.launchInfo(pid:)`：`KERN_PROCARGS2` 只读拷贝，C 侧 `fg_process_arguments` 使用 `sysctl`，解析 argc/argv/env；
- `GraphicsBackendProbe`：先读 `CX_GRAPHICS_BACKEND`/`FRAMEGAUGE_GRAPHICS_BACKEND`，否则一次 `lsof -p PID -F n` 扫描 D3DMetal/DXVK/MoltenVK；取不到返回 nil，界面显示“未识别”；
- `GameIdentityProbe.resolve(process:launch:detectBackend:)` 是系统层入口；AppModel 在 `Task.detached` 中调用，避免阻塞主线程。

## 界面

仪表盘新增“游戏身份 · 与运行进程分开”：

- 显示 `summary`、稳定标识、来源、Bottle 路径；
- 名称输入框 + “确认名称”，按 key 记忆在 `UserDefaults` 的 `gameIdentityNames`；
- 显示已拒绝的晚到写入次数；
- 历史列表与详情标题优先使用 `gameIdentity.displayName`，详情显示 EXE、Bottle、后端与置信度。

## 测试

`GameIdentityTests`（8 项）：

1. PID/进程名变化与 Bottle 搬家后 key 不变；
2. 同名 EXE 不同 Bottle 不合并；
3. 原生 Bundle 使用 Bundle ID，缺失时降级为路径与 unknown；
4. 用户改名不改 key，空白名称忽略；
5. identity 不含 PID；
6. 旧 payload 缺 `gameIdentity` 解码为 nil；
7. 导出 CSV/JSON 携带稳定 key 与名称；
8. `winetemp` 启动副本不进入 key，换临时目录重启仍同 key。

真实对象：PID 20349、启动微秒来自 `ProcessCatalog`，HUD 图层 `CAMetalLayer: WineMetalView`，目标进程与 HUD 标记 PID 一致；181 个批次无 PID 不一致。
