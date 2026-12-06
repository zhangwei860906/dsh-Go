# 真机 XCUITest 签名与 golden 基线（2026-11-30 线 D 记录）

本文件只记录现象、证据与本机可执行动作。真机安装、重签 App、修改基线都不在这里做。

## 结论

1. `paw_agent_mobile_shell_test.dart` 的 golden 比对失败**不是 UI 回归，也不是基线错误**：那次运行把
   `/private/tmp/dsh-test-fonts`（STHeiti 冒充 Noto 的符号链接目录）给了测试，字形栅格全变，布局没变。
   换成真 Noto Sans CJK（`$HOME/.cache/dsh-go-test-fonts`）后同一测试三项全过。
2. 真机 XCUITest 目前**被签名的 runner 卡住**，不是工程配置错误：9 个 profile 都只覆盖
   `com.zhangwei.dshgo.pawtest`、`.ShareExtension`、`.CompanionWidget`，没有
   `com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner`，也没有通配 profile；钥匙串身份有效，
   但 Xcode 账户处于登出状态（`xcodebuild` 报 `No Accounts`），本机也没有 App Store Connect 密钥。
3. 解决办法只有“让 Xcode 能替 runner 申请 App ID + Development profile”这一条路，需要用户登录一次，
   或者提供 App Store Connect API Key。脚本已经写好，签好名后一条命令可跑。

## 1. golden 失败：换了 CJK 字体，不是回归

失败测试（唯一）：
`app/test/ui/apps/paw_agent_mobile_shell_test.dart` → `portrait and landscape candidate captures from actual widgets`

| 基线 | 16:26 结果 |
| --- | --- |
| `goldens/paw-agent-shell-portrait.png` | 4.81%，15819 像素 |
| `goldens/paw-agent-shell-history.png` | 3.06%，10059 像素 |
| `goldens/paw-agent-shell-landscape.png` | 未执行（前两次报错后测试中止），不代表通过 |

证据链：

- `app/test/support/test_fonts.dart` 从 `DSH_TEST_FONT_DIR` 取字体，缺省 `/usr/share/fonts/noto-cjk`；
  本机没有这个目录，严格检查会直接失败（不带环境变量跑就是这句 `Test font missing`）。
- 本机有两套“Noto”：
  - `$HOME/.cache/dsh-go-test-fonts`：真 Noto Sans CJK（Regular 18 MB / Light 18 MB / Bold 20 MB）；
  - `/private/tmp/dsh-test-fonts`：`NotoSansCJK-*.ttc` 指向 `/System/Library/Fonts/STHeiti *.ttc` 的符号链接。
- 用 STHeiti 目录重跑，产出的 `_testImage.png` 与 16:26 的失败快照**逐像素相同（差异 0 像素）**，
  说明那次失败运行用的就是 STHeiti。
- 用真 Noto 目录重跑，同一测试 **三项全部通过**。
- 差异图特征：文字位置、行高、宽度、`bbox` 完全一致，只有字形边缘与笔画粗细不同（全角标点更明显）。

处置：**不更新基线**。用 `tooling/ios/test-goldens.sh` 固定字体目录再比对；脚本按 SHA-256 校验
三个 ttc，指到替代字体目录时直接拒绝比对，避免再出现“看起来像 UI 回归”的假失败。

顺带发现：仓库里旧的 golden（`fork_toast`、`plus_panel` 等）即使换真 Noto 也失败（约 2%），
说明它们是在别的字体栈上生成的，属于既有环境问题，与本线无关，不要顺手更新。

## 2. 签名现状

工程侧（`app/ios/Runner.xcodeproj`，scheme `PhoneRunner`）：

- `PhoneRunnerUITests` 的 `PRODUCT_BUNDLE_IDENTIFIER = com.zhangwei.dshgo.pawtest.PhoneRunner`，
  XCUITest 的 runner App 是它加 `.xctrunner` → `com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner`。
- `CODE_SIGN_STYLE = Automatic`，工程里没有写死 `DEVELOPMENT_TEAM`，所以靠命令行/账户。
- scheme 的 BuildAction 为空、TestAction 只挂 `PhoneRunnerUITests`，**只安装 runner**，
  不改 `com.zhangwei.dshgo.pawtest` 的 Bundle ID、签名与数据（测试代码按 bundle id 启动已装 App）。
- `tooling/ios/phone-runner.sh` 原本就写着要在 Xcode 用同一 Team 签名。

钥匙串与 profile（只读取证）：

- 身份：`Apple Development: Wei Zhang (8HH9R6CQ5J)`（E6030BFD…8835）、
  `Apple Distribution: Wei Zhang (G7SD32B8B5)`（71CC1EEF…3BF4），均有效。
- 团队：`G7SD32B8B5`（Individual，Wei Zhang）。
- 设备 `00008140-00010D503647801C` 已登记在该团队：3 个 development profile 与 3 个 Ad Hoc profile
  的设备列表里都有它（共 6 个命中），Store profile 没有设备列表。

| profile | UUID | App ID | 设备 | 到期 |
| --- | --- | --- | --- | --- |
| iOS Team Provisioning Profile: com.zhangwei.dshgo.pawtest | 1f9bdb90-31d4-41e1-9695-13f4b5dcc48b | G7SD32B8B5.com.zhangwei.dshgo.pawtest | 含 | 2027-11-29 |
| …: com.zhangwei.dshgo.pawtest.ShareExtension | 648e3782-ff65-4cf9-835a-e09657fce81c | …pawtest.ShareExtension | 含 | 2027-11-29 |
| …: com.zhangwei.dshgo.pawtest.CompanionWidget | 45b4a760-4dd2-4d4c-a3e2-2ff95c9ac7c4 | …pawtest.CompanionWidget | 含 | 2027-11-29 |
| Ad Hoc: com.zhangwei.dshgo.pawtest | af399e13-3f4e-4935-93aa-16d1a51130d0 | …pawtest | 含 | 2027-11-30 |
| Ad Hoc: .ShareExtension / .CompanionWidget | 1f7b0364… / ecc201ba… | … | 含 | 2027-11-30 |
| Store: app / .ShareExtension / .CompanionWidget | 1e909f64… / 78fd6e94… / 78d6e655… | … | 无（商店） | 2027-11-30 |

没有任何 profile 的 App ID 是 `com.zhangwei.dshgo.pawtest.PhoneRunner*` 或通配。

账户与密钥：

- `com.apple.dt.Xcode` 里仍有账户残留（`IDEProvisioningTeamByIdentifier` → 团队 G7SD32B8B5；
  `DVTDeveloperAccountManagerAppleIDLists` 记录 `App Store Product Source Accounts: 8F909B73-…`
  于 2026-11-29 21:26 UTC），但 16:38 的 `xcodebuild` 已报 `No Accounts`，即账户/会话不再可用。
- 无 `~/.appstoreconnect`、无 `AuthKey_*.p8`、无 fastlane 配置、无 ASC 相关环境变量。

设备：`张威的iPhone`（00008140-00010D503647801C，physical，connected），已装
`DSH Go PAW` `com.zhangwei.dshgo.pawtest` 1.3.0 (10)。

## 3. 可行解法

A. **Xcode 登录一次（最小动作，推荐）**
   Xcode → Settings → Accounts → `+` → Apple ID（团队 Wei Zhang，G7SD32B8B5）。
   之后 `tooling/ios/ui-test-device.sh`（或原来的 `xcodebuild … -allowProvisioningUpdates`）会自动
   创建/复用 `iOS Team Provisioning Profile: com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner`。
   只有 runner 这一个 App ID 是新增；App 自己的 profile、Bundle ID、安装数据都不动。

B. **App Store Connect API Key（适合无人值守）**
   App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys，
   生成 Key，下载一次 `.p8`，记下 Key ID 与 Issuer ID，然后：
   `ASC_KEY_PATH=…/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_KEY_ISSUER=<uuid> tooling/ios/ui-test-device.sh`
   脚本会自动加 `-authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID`。

C. **门户手工建（仍然要登录 + 双因素）**
   注册 App ID `com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner`（Explicit，UI 测试不需要额外能力），
   用证书 `Apple Development: Wei Zhang (8HH9R6CQ5J)` 和设备 `00008140-00010D503647801C`
   生成 iOS App Development profile，下载后双击装入。

不做：改 App Bundle ID、用免费个人团队重签、覆盖或删除现有 profile、更新 golden 基线。

## 4. 本机命令

```bash
# 只读盘点签名现状（不生成、不安装、不启动测试）
tooling/ios/ui-test-signing.sh          # 现在返回 2：缺 runner profile

# 真机跑 XCUITest（需要 A 或 B 的认证）
tooling/ios/ui-test-device.sh

# golden 比对（固定真 Noto，拒绝替代字体）
tooling/ios/test-goldens.sh test/ui/apps/paw_agent_mobile_shell_test.dart \
  --plain-name "portrait and landscape candidate captures from actual widgets"
```

`FLUTTER` 默认取 PATH 里的 `flutter`；本机没进 PATH 时用
`FLUTTER=/Users/zhangwei/flutter/bin/flutter`。

2026-11-30 复核结果：

- `ui-test-signing.sh` → 退出 2，输出“no iOS App Development profile covers
  com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner”。
- 在本工作树用 `xcodebuild build-for-testing … -allowProvisioningUpdates DEVELOPMENT_TEAM=G7SD32B8B5`
  复核（`build-for-testing` 不安装、不运行），仍在 provisioning 阶段失败，错误与 16:38 相同：
  `error: No Accounts: Add a new account in Accounts settings. (in target 'PhoneRunnerUITests' …)`
  `error: No profiles for 'com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner' were found …`。
  即账户未登录这一点现在是实时的，不只是旧日志。
- `test-goldens.sh` 跑 `paw_agent_mobile_shell_test.dart` → 5/5 通过。
- `test-goldens.sh` 跑 16:26 那次的四个定向套件（`test/ui/apps/world_portal_test.dart`、
  `test/links/app_links_test.dart`、`test/ui/apps/paw_agent_mobile_shell_test.dart`、
  `test/ui/apps/paw_dsh_agent_page_test.dart`）→ 29/29 通过（原为 28 通过 + 1 失败）。
- 用 `DSH_TEST_FONT_DIR=/private/tmp/dsh-test-fonts` 调 `test-goldens.sh` → 退出 2 并拒绝比对。

建议把 `/private/tmp/dsh-test-fonts`（STHeiti 冒充 Noto 的临时目录）改名或删除，避免再被当成
测试字体目录；不要在它的基础上重新生成任何基线。

## 5. 边界

- 没有改 App Bundle ID，没有重签、覆盖或卸载已安装的 `com.zhangwei.dshgo.pawtest`（1.3.0 / 10）。
- 没有生成、删除或替换任何 profile；没有用免费个人团队签名。
- 没有更新任何 golden 基线；`app/test/ui/apps/goldens/` 三个 PNG 与失败前一致。
- 真机上的 XCUITest 需要 A/B/C 之一完成后才能跑；`ui-test-device.sh` 会在认证缺失时提前退出。
