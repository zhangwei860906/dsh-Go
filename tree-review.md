# tree-review.md — 双树审查表（governance/trading-agent-mobile-20261202）

- 基点：Build 2 native pin `78838a4c28e67fc35ec1f413d7477de6529caafe`（1.3.2+2）
- 合并后 HEAD：`81614fa2996a4c6f1f1e493df046d900ade7c830`（双亲：78838a4c + 55729e32）
- merge-base：`baa92082139137372392a56075c85c1522f90dc0`
- 生成时间：2026-12-02T15:35Z（mobile-base lane，只读数据采集）

## 1. 三点净增量 `git diff --stat 78838a4c...HEAD`

即合并相对 Build 2 原生引脚的净变化（Build 2 优先裁决后的残留）：

```
 app/lib/update/release_desk.dart       | 12 ++++++++++++
 app/test/update/release_desk_test.dart |  6 ++++++
 2 files changed, 18 insertions(+)
```

→ 仅「container 1.3.1+25 增量」中与 Build 2 不冲突的 2 处（installUrlFromNotes 辅助函数 + 其测试），其余 container 侧版本号/安装路径被 Build 2 更权威版本取代，见 merge-notes.md。

## 2. 全量 `git diff --shortstat baa92082..HEAD`

```
68 files changed, 9028 insertions(+), 2134 deletions(-)
```

（Build 2 侧 31 提交 + container 侧 1 提交的合并结果相对共同祖先 baa92082 的全量变化）

## 3. 关键目录 diff（baa92082..HEAD）

### `app/lib/ui/apps/`（9 文件 +363/−48）

| 文件 | 变化 | 备注 |
|---|---|---|
| `paw_app_page.dart` | +144 大改 | Build 2 侧 app 面 |
| `paw_dsh_agent_page.dart` | 9 行 | 含 **ebaa0eed** timeout 修复（保留 ✅） |
| `paw_native_document.dart` | +49 | — |
| `paw_native_read_page.dart` | +26 | — |
| `paw_native_release.g.dart` | 8 行 | 生成文件 |
| `paw_trading_entry.dart` | **+119 新增** | PAW 交易 handoff（保留 ✅，仅 Build 2 有） |
| `paw_workbench_transport.dart` | 6 行 | — |
| `paw_workbench_world.dart` | +37 | — |
| `world_portal.dart` | +13 | 灵动岛入口 push PawDshAgentPage |

### `app/lib/state/`（4 文件 +42/−19）

| 文件 | 变化 | 备注 |
|---|---|---|
| `app_info.dart` | 2 行 | 版本常量（裁决取 1.3.2+2） |
| `chat_state.dart` | +5 | Build 2 侧 |
| `goal_dock_state.dart` | 4 行 | — |
| `hosts_state.dart` | +50/−19 | Build 2 侧主机状态 |

### `app/lib/update/` + `app/lib/ui/update/`（9 文件 +882/−141）

release-desk 全链路（automatic_channel_receipt +259、channel_acceptance_page 大改、release_desk.dart +394）为 Build 2 侧 26/27/28 构建与 remote wire 的主要增量；其中 release_upgrade_page.dart 的 +91/−… 已按 Build 2 verified handoff 裁决。

## 4. 关键对象核对

| 对象 | 状态 |
|---|---|
| `paw_trading_entry.dart` | 合并树内存在（blob c250f160）✅ |
| `ebaa0eed` | `git log --oneline 78838a4c -- app/lib/ui/apps/paw_dsh_agent_page.dart` 命中，修复文本在合并树 L183-184 ✅ |
| `installUrlFromNotes` | 保留并注释标注（superseded 调用点）✅ |
| 版本号 | pubspec / app_info 均为 `1.3.2+2` ✅ |
| 冲突标记 | 严格模式 0 残留；`git diff --check` clean ✅ |
