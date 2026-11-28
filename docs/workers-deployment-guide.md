# Workers 部署实战指南

> 已废弃方案（2026-11-21）：本指南适用于旧版自托管代理，不是当前 iOS 应用的依赖或发布步骤。当前版本直接使用 Apple 本机翻译或用户主动配置的接口；请查看[产品范围](product-scope.md)。

本文档提供 Mural 翻译代理 Workers 的实际部署步骤。

## 前提条件

1. **Cloudflare 账号**（免费计划即可）
2. **OpenAI API Key**（需要有正余额）
3. **Node.js 18+** 和 npm

## 一、安装 Wrangler CLI

```bash
npm install -g wrangler
```

验证安装：

```bash
wrangler --version
```

## 二、登录 Cloudflare

```bash
wrangler login
```

这会打开浏览器进行 OAuth 授权。

## 三、配置 API Key

在 `workers/translation-proxy/` 目录创建 `.dev.vars` 文件（本地开发用）：

```bash
cd workers/translation-proxy
echo "OPENAI_API_KEY=sk-proj-your-actual-key-here" > .dev.vars
```

⚠️ **重要**：`.dev.vars` 已添加到 `.gitignore`，不会被提交到 Git。

## 四、本地测试

```bash
npm install
wrangler dev
```

在浏览器打开 `http://localhost:8787/health`，应该看到：

```json
{"status":"ok","timestamp":1730000000000}
```

测试翻译接口（新开终端）：

```powershell
# Windows PowerShell
$body = @{
    text = "Hello, world!"
    source_language = "英语"
    target_language = "中文"
} | ConvertTo-Json -Compress

curl.exe -X POST http://localhost:8787/translate `
  -H "Content-Type: application/json" `
  -d $body
```

```bash
# macOS/Linux
curl -X POST http://localhost:8787/translate \
  -H "Content-Type: application/json" \
  -d '{
    "text": "Hello, world!",
    "source_language": "英语",
    "target_language": "中文"
  }'
```

## 五、部署到生产环境

### 5.1 设置生产密钥

```bash
wrangler secret put OPENAI_API_KEY
```

输入你的 OpenAI API Key 并回车。这会安全地存储密钥，不会出现在代码中。

### 5.2 部署

```bash
wrangler deploy
```

部署成功后会显示 Workers URL，例如：

```
Published mural-translation-proxy (0.42 sec)
  https://mural-translation-proxy.your-subdomain.workers.dev
```

### 5.3 验证部署

```bash
curl https://mural-translation-proxy.your-subdomain.workers.dev/health
```

## 六、更新 iOS 应用配置

1. 打开 `apps/ios/Core/TranslationConfiguration.swift`
2. 修改第 5 行：

```swift
private let defaultProxyURL = "https://mural-translation-proxy.your-subdomain.workers.dev"
```

3. 重新构建 iOS 应用

## 七、监控和统计

### 查看实时日志

```bash
wrangler tail
```

### 查看统计信息

访问 `https://your-worker-url.workers.dev/stats`

返回示例：

```json
{
  "analytics": {
    "totalRequests": 1250,
    "successfulRequests": 1198,
    "failedRequests": 52,
    "successRate": "95.84%",
    "totalTokens": 45820,
    "estimatedCost": "$0.0275",
    "uptime": "12 hours",
    "topLanguagePairs": [
      {"pair": "英语->中文", "count": 580},
      {"pair": "中文->英语", "count": 420},
      {"pair": "日语->中文", "count": 198}
    ]
  },
  "cache": {
    "size": 856,
    "maxSize": 1000,
    "hitRate": 2.3
  }
}
```

## 八、故障排查

### 问题 1：部署失败 "Authentication error"

**解决**：重新登录

```bash
wrangler logout
wrangler login
```

### 问题 2：API 调用失败 "Service temporarily unavailable"

**原因**：OpenAI API Key 未设置或无效

**解决**：

1. 检查密钥是否正确设置：

```bash
wrangler secret list
```

2. 更新密钥：

```bash
wrangler secret put OPENAI_API_KEY
```

### 问题 3：速率限制 429 错误

**原因**：单个 IP 超过 60 请求/分钟

**解决**：

- 正常用户：等待 1 分钟后自动恢复
- 如需调整：修改 `src/ratelimit.ts` 中的 `maxRequests` 和 `windowMs`

### 问题 4：CORS 错误

**检查**：Workers 已默认启用 CORS（`Access-Control-Allow-Origin: *`）

如果还有问题，检查请求是否正确：

- 使用 HTTPS（不是 HTTP）
- 正确设置 `Content-Type: application/json`

## 九、成本估算

基于 Cloudflare Workers 免费计划：

- **请求数**：10 万/天（Workers 免费）
- **CPU 时间**：10 ms/请求（Workers 免费）
- **OpenAI API**：
  - 模型：gpt-4o-mini
  - 输入：$0.15 / 1M tokens
  - 输出：$0.60 / 1M tokens
  - 平均每次翻译：30 tokens 输入 + 15 tokens 输出
  - 成本：约 $0.014 / 100 次翻译

**旅行周使用**（每天 50 次翻译 × 7 天 = 350 次）：

- Workers 成本：$0（免费额度内）
- OpenAI 成本：约 $0.05
- **总计：约 $0.05/周**

缓存命中后可节省约 30%：**$0.035/周**

## 十、自定义域名（可选）

如果你有自己的域名：

1. 在 Cloudflare 添加域名
2. 在 `wrangler.toml` 添加：

```toml
routes = [
  { pattern = "translate.yourdomain.com/*", custom_domain = true }
]
```

3. 重新部署：

```bash
wrangler deploy
```

## 十一、多环境部署

项目已配置开发和生产环境：

```bash
# 部署到开发环境
wrangler deploy --env dev

# 部署到生产环境
wrangler deploy --env production
```

开发环境和生产环境使用独立的密钥：

```bash
# 开发环境
wrangler secret put OPENAI_API_KEY --env dev

# 生产环境
wrangler secret put OPENAI_API_KEY --env production
```

## 相关文档

- [Cloudflare Workers 文档](https://developers.cloudflare.com/workers/)
- [Wrangler CLI 参考](https://developers.cloudflare.com/workers/wrangler/)
- [Workers 优化功能说明](workers-optimization.md)
- [快速开始指南](../QUICK_START.md)
