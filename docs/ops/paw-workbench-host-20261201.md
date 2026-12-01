# PAW 插件工作台宿主接入 · 候选与治理状态（2026-12-01）

## 状态

源码与候选已完成，**未取得 Owner 正式升级批准，不宣称正式交付**。正式手机安装与影响 App 的远程配置受 2026-12-01 统一升级授权规则约束；信任根 `/Library/Application Support/PAWReleaseAuthority` 未登记，检查器返回 `PAW_USER_UPGRADE_REQUIRED`。

## 已完成

- 原生 `ios/paw-app-container@2f160d06`；App 二进制源码提交 `46285d2e`。
- 工作台从 DSH 主机加载同源 23.1.2 页面：契约 v2（74 读 / 13 写）、artifact/adapter SHA 双重校验、宿主存储、原确认、DSH 会话交接、`dshgopaw://paw/workbench` 深链、断线保留页面。
- 宿主插件真实挂载后：无 cookie 401；有 cookie 200；真实读 projects/assets/ddc（879KB）；`conv-2bad1d6716af` 草稿 revision 50→51 并回读；`create_project` 保留原拒绝 `NEXUS_OBJECT_NOT_FOUND` 不重试。
- 页面路由审计：12 个一级页 PASS、18 次真实读、0 写、0 溢出、0 console error。
- Build 1.3.1 (14) IPA：`d488f4cb7ecc9682396d7d7ca499edd82b30f0ae8588cd48609cdad5dc5e2bd6`，Ad Hoc（G7SD32B8B5），deep verify PASS。

## 已回退/停止

- 宿主插件已从 `~/.dsh-beta/profiles/web` 移除；候选宿主已停止。
- 手机仍为候选 1.3.1 (14)（12:29 规则生效前安装）；回滚 1.3.0 (13) 连续 4 次被 iPhone 安装服务中断（`IXRemoteErrorDomain 6`），USB 未识别为 USB 传输；OTA 回滚页 `https://mac-studio.tail40fc24.ts.net:9443/install.html` 已就绪。
- 正式站点 23.1.2 未发布。

## 证据

- 前端 `evidence/unification-20261201/CANDIDATE-1.3.1-14.md`、`candidate-1.3.1-14.json`、`route-audit-20261201.json`。
- 本机候选包 `/Users/zhangwei/Workspace-Admin/paw-release-candidate-20261201/`。
- 原生测试：workbench/portal/app page/app links 31 项通过；l10n check 通过；archive/export/codesign 通过。

## 继续条件

Owner 登记/App 升级批准后，按任务单重新执行正式安装与 A1–A6；在此之前不重复安装、不发布站点、不改手机配置。
