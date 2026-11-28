# Mural Translation Proxy

> 已废弃方案（2026-11-21）：这是旧版共享翻译代理的历史文档，不属于当前产品或发布流程。当前应用不包含后端；请查看[当前产品范围](../../docs/product-scope.md)。

这是一个部署在 Cloudflare Workers 上的免费翻译代理服务，为 Mural iOS 应用提供翻译功能，让用户无需配置 API key 即可使用。

## 特性

- ✅ 完全免费部署（Cloudflare Workers 免费层级：每天 100,000 请求）
- ✅ 全球 CDN 加速，低延迟
- ✅ 支持流式翻译
- ✅ OpenAI Chat Completions API 兼容
- ✅ 简化的翻译端点
- ✅ 自动语言检测

## 部署步骤

### 1. 安装依赖

```bash
cd workers/translation-proxy
npm install
```

### 2. 登录 Cloudflare

```bash
npx wrangler login
```

### 3. 配置 API Key

```bash
# 设置 OpenAI API Key（必需）
npx wrangler secret put OPENAI_API_KEY
# 输入你的 OpenAI API key

# 可选：设置 DeepL API Key（备用）
npx wrangler secret put DEEPL_API_KEY
```

### 4. 部署

```bash
npm run deploy
```

部署成功后会得到一个 URL，类似：`https://mural-translation-proxy.你的用户名.workers.dev`

### 5. 测试

```bash
# 健康检查
curl https://mural-translation-proxy.你的用户名.workers.dev/health

# 测试翻译（简化端点）
curl -X POST https://mural-translation-proxy.你的用户名.workers.dev/translate \
  -H "Content-Type: application/json" \
  -d '{
    "text": "Hello, how are you?",
    "source_language": "英语",
    "target_language": "中文"
  }'

# 测试翻译（OpenAI 兼容端点）
curl -X POST https://mural-translation-proxy.你的用户名.workers.dev/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "messages": [
      {"role": "system", "content": "You are a translator. Translate to Chinese."},
      {"role": "user", "content": "Hello, how are you?"}
    ],
    "stream": false
  }'
```

## API 端点

### 1. 健康检查

```
GET /health
```

返回：
```json
{"status": "ok", "timestamp": 1234567890}
```

### 2. OpenAI 兼容端点（推荐）

```
POST /v1/chat/completions
```

请求体：
```json
{
  "messages": [
    {"role": "system", "content": "Translate to Chinese"},
    {"role": "user", "content": "Hello"}
  ],
  "stream": true
}
```

### 3. 简化翻译端点

```
POST /translate
```

请求体：
```json
{
  "text": "Hello",
  "source_language": "英语",
  "target_language": "中文",
  "stream": false
}
```

## iOS 应用集成

部署完成后，将 Workers URL 更新到 iOS 应用的默认配置中：

```swift
// apps/ios/Core/TranslationConfiguration.swift
public init(
    baseURL: String = "https://mural-translation-proxy.你的用户名.workers.dev",
    ...
)
```

## 成本估算

Cloudflare Workers 免费层级：
- 每天 100,000 个请求
- 每个请求最多 10ms CPU 时间
- 完全足够个人使用

OpenAI API 成本（使用 gpt-4o-mini）：
- 输入：$0.15 / 1M tokens
- 输出：$0.60 / 1M tokens
- 平均每次翻译约 100 tokens，成本约 $0.00006
- 1000 次翻译约 $0.06

## 安全建议

1. **速率限制**：考虑添加 Cloudflare Rate Limiting 规则
2. **使用监控**：通过 Cloudflare Dashboard 监控用量
3. **API Key 轮换**：定期更换 OpenAI API Key
4. **仅供个人使用**：不要公开分享你的 Workers URL

## 故障排查

### Workers 部署失败

```bash
# 检查账户状态
npx wrangler whoami

# 查看日志
npm run tail
```

### API Key 未设置

```bash
# 列出所有 secrets
npx wrangler secret list

# 重新设置
npx wrangler secret put OPENAI_API_KEY
```

## 升级方案

如果流量超过免费额度，可以考虑：

1. **Cloudflare Workers Paid**：$5/月，1000 万请求
2. **使用 DeepL API**：翻译质量更好，有免费额度
3. **添加缓存**：使用 Cloudflare KV 缓存常见翻译
4. **多 API Key 轮询**：配置多个 OpenAI key 分散负载
