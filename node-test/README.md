# 节点测速（GitHub Actions 版）

每天 09:14（北京时间）自动测：出口国家/IP类型、延迟、速率、AI/视频连通性。
GitHub runner UDP 通，WireGuard 与 MASQUE-H3 直测，不推断。
延迟/速率是欧美 runner 视角，不是手机本地值；国家、IP 类型、AI/视频可达性可信。

## 需要的 Secrets（Settings → Secrets and variables → Actions）
- `SUB_URL`（必填）：合并订阅链接
- `WARP_SUB_URL`（可选）：Warp 订阅链接；不填时从合并订阅链接自带凭据构建 MASQUE/WG 配置，只需 SUB_URL
- `CF_API_TOKEN` / `CF_ACCOUNT_ID` / `KV_NAMESPACE_ID`（可选）：填了就把结果写 Cloudflare KV 更新订阅名字；不填只提交 node-meta.json 回仓库

筛选与改名在合并订阅 Worker 侧执行（短名、AI✓影✓、死两天剔除），本脚本只产出 node-meta.json。
