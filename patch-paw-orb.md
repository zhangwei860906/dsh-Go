# patch-paw-orb — 浮球 open_agent 改为投递 open-agent 原生意图（paw 仓侧改动）

> 对应 G1-03 / G1-05（S1 统一入口）。`agent-orb.js` 在 **paw 仓**（本仓无此文件），
> 本仓只实现接收侧；本文件描述 orb 侧改动，由 lead 归并到 paw 仓。
> 本仓接收侧：`app/lib/ui/apps/paw_app_page.dart` 挂 `PawAgentOpen` JavaScriptChannel，
> 解析后调用 `PawAgentSheetHost.deliverIntent(intent)` 唤起单例 Sheet 宿主。

## 1. 目标

浮球的 `open_agent` 动作**不再在网页内打开 agent**（不再改 DOM / 页面内面板），
改为向原生投递一条 `open-agent` 意图；原生把智能体开进单例 Sheet 宿主
（`app/lib/ui/apps/paw_agent_sheet_host.dart`），两入口同会话（G1-01）。

## 2. agent-orb.js 改动（paw 仓）

把 `open_agent()` 内的网页内打开逻辑替换为投递（保留幂等防抖，避免连点重复投递）：

```js
function postOpenAgent() {
  var envelope = JSON.stringify({
    // 动作名固定；原生侧只认这一个值。
    intent: 'open-agent',
    // G2 TradingContextEnvelope v1 占位字段（E1–E9）。S1 原生侧只透传不消费；
    // 缺项必须显式 null，不得猜测、不得沿用上一条消息残留值（G2 规则）。
    dsh_host: null,        // E1 承载会话的 DSH 主机（原生回填）
    session_id: null,      // E2 单例宿主会话 id（原生回填）
    market: null,          // E3 交易页对象
    exchange: null,
    symbol: null,
    product_type: null,
    account_id: null,      // E4 须由原专业接口回读，不得用页面缓存
    environment: null,     // E5 PAPER_SIM / LIVE
    page_object: null,     // E6 持仓/订单/期权合约/页面
    chart_period: null,    // E7 图表周期
    binding_mode: 'follow',// E8 默认 follow（显式标注）
    position_epoch: null   // E9 绑定代次
  });
  // iOS WKWebView：走 message handler。
  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.PawAgentOpen) {
    window.webkit.messageHandlers.PawAgentOpen.postMessage(envelope);
    return;
  }
  // Android / 其他 WebView：走注入的 JS channel 对象。
  if (window.PawAgentOpen && typeof window.PawAgentOpen.postMessage === 'function') {
    window.PawAgentOpen.postMessage(envelope);
  }
  // 两个桥都缺失（旧宿主/桌面浏览器）时保持原网页内打开作为降级。
}
```

## 3. 兼容与回滚

- channel 名 `PawAgentOpen` 与本仓 `paw_app_page.dart` 注册名一致；改名需两侧同步。
- 若用户版本仍是旧 App（无该 channel），orb 自动降级为原网页内打开，不丢功能。
- 投递失败不回退弹窗，静默失败即可（点击浮球应永远有反馈，由原生聚焦兜底）。

## 4. 验证提示（lead 归并后）

1. 点浮球 → 原生半屏 Sheet 打开（G1-03），不再出现网页内 agent 面板。
2. 已打开时连点浮球 → 不叠窗口、不新建会话（G1-05）。
3. 收下信封字段在原生 `PawAgentOpenIntent`（`app/lib/state/paw_agent_intent.dart`）
   中全部可解析、缺项为 null（G2 schema 冻结前仅透传）。
