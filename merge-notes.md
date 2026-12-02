# merge-notes.md — governance/trading-agent-mobile-20261202

Merge: `78838a4c` (Build 2 native pin, 1.3.2+2) ← `55729e32` (container 1.3.1+25)
Merge commit: `81614fa2` ｜ merge-base: `baa92082` ｜ 2026-12-02T15:34:42Z (mobile-base lane)
规则：Build 2 优先；container 增量逐项标注；`ebaa0eed` 保留；`paw_trading_entry.dart` 保留。

## 冲突文件裁决（5 个，每文件一行）

| 文件 | 裁决 |
|---|---|
| `app/pubspec.yaml` | **Build 2 优先**：保留 `version: 1.3.2+2`。container 的 `1.3.1+25` 被 Build 2 的「下一个唯一版本号」a6f89191 取代；container 提交 55729e32 仍留在合并历史中。 |
| `app/lib/state/app_info.dart` | **Build 2 优先**：默认版本常量保留 `'1.3.2+2'`（与 pubspec 同步，受 tooling 测试约束）。 |
| `app/lib/ui/update/release_upgrade_page.dart` | **Build 2 优先（整段）**：保留 verified `installationHandoff` 流程（`record.installationHandoff` → `releaseIosHandoffProvider`）。container 的 Safari `install_url` 直开路径被 Build 2 的「verified owner install handoff」（2222f5ef / 9e326418 线）取代，逐项标注为 superseded。 |
| `app/lib/update/release_desk.dart` | **双侧都留**：Build 2 的 `approvedInstallOrigin` 常量 + container 的 `installUrlFromNotes()` 辅助函数互不重叠。函数保留并加注释标注为「container 1.3.1+25 增量；调用点已被 verified handoff 取代，仅作契约参考」。 |
| `app/test/update/release_desk_test.dart` | **双侧都留**：Build 2 的 remote-wire 测试组 + container 的 `installUrlFromNotes` 测试（顺序拼接，无语义冲突）。 |

## 自动保留（单侧存在，无冲突）

- `ebaa0eed`（timeout 修复）：只在 Build 2 侧 → 合并结果含修复（`app/lib/ui/apps/paw_dsh_agent_page.dart` L183-184：verified role 之后的超时归为 inventory read，不再误报 `PAW_TRADING_ROLE_TIMEOUT`）。✅ 保留
- `app/lib/ui/apps/paw_trading_entry.dart`（119 行，PAW 交易 handoff）：只在 Build 2 侧 → 完整保留（stage 0，无冲突）。✅ 保留

## 净增量核对

`git diff --stat 78838a4c...HEAD` = 2 文件 +18 行（仅上述被保留的 container 增量）。
`git diff --check` 干净；真实冲突标记 0 残留（webrtc license 文本中的 `====` 为第三方原文）。
