# PAW 插件工作台宿主接入 · 候选与治理状态（2026-12-01 13:12）

## 状态

源码与候选已完成，**未取得 Owner 正式升级批准，不宣称正式交付**。正式手机安装与影响 App 的远程配置受 2026-12-01 统一升级授权规则约束；信任根未登记，检查器返回 `PAW_USER_UPGRADE_REQUIRED`。

## 候选

- 原生 `ios/paw-app-container@a0c22af2`；App `1.3.1 (15)`，IPA SHA `27ef033c1c24aea9b5501d3e7fbbed6c44659eaafda3555c7089be5efd455556`，Ad Hoc（G7SD32B8B5），deep verify PASS。
- 工作台：契约 v2（74 读/13 写）、artifact/adapter SHA、宿主存储、原确认、DSH 会话交接、深链、断线保留、原网站入口。
- 真实宿主验证：无 cookie 401；有 cookie 200；真实读 projects/assets/ddc；草稿 rev 50→51 回读；`create_project` 保留 `NEXUS_OBJECT_NOT_FOUND` 不重试。
- 路由审计 39 个路由运行 PASS（33 移动 + 6 桌面；78 读/0 写/0 溢出/0 console error）；原生测试 32 项通过。
- 宿主插件已从 `~/.dsh-beta/profiles/web` 移除，候选宿主已停止；站点 23.1.2 未发布。

## 手机

- 仍为 1.3.1 (14)（规则生效前安装，SHA `d488f4cb…`）；不是候选 15。
- 回滚 1.3.0 (13) 四次失败（`IXRemoteErrorDomain 6`）；OTA 页 `https://mac-studio.tail40fc24.ts.net:9443/install.html` 已就绪。

## 继续条件

Owner 登记/App 升级批准后，从最终 HEAD 复核 Build 15，执行正式安装、站点发布与 A1–A6；在此之前不重复安装、不发布站点、不改手机配置。
