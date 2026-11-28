# 翻译代理部署指南

> 已废弃方案（2026-11-21）：本文是旧版 Cloudflare Workers 代理的部署说明。当前产品不运行自营代理，也不依赖此服务；请使用[当前产品范围](../docs/product-scope.md)与[App Store 发布清单](../docs/app-store-release.md)。

这是一份完整的部署指南，帮助你在 Cloudflare Workers 上部署免费的翻译代理服务。

## 前提条件

- Cloudflare 账号（免费）
- OpenAI API Key（或兼容服务的 key）
- Node.js 18+ 和 npm

## 第一步：创建 Cloudflare 账号

1. 访问 https://dash.cloudflare.com/sign-up
2. 注册免费账号
3. 验证邮箱

## 第二步：获取 OpenAI API Key

1. 访问 https://platform.openai.com/api-keys
2. 创建新的 API key
3. 保存好 key（只显示一次）

推荐使用 `gpt-4o-mini` 模型，成本低廉：
- 输入：$0.15 / 1M tokens
- 输出：$0.60 / 1M tokens
- 平均每次翻译约 $0.00006

## 第三步：安装依赖

```bash
# 进入项目目录
cd workers/translation-proxy

# 安装依赖
npm install
```

## 第四步：登录 Cloudflare

```bash
npx wrangler login
```

这会打开浏览器让你授权 Wrangler CLI。

## 第五步：配置 API Key

```bash
# 设置 OpenAI API Key
npx wrangler secret put OPENAI_API_KEY
# 粘贴你的 OpenAI API key 并按回车
```

## 第六步：部署

```bash
npm run deploy
```

成功后会显示你的 Workers URL，例如：
```
Published mural-translation-proxy
  https://mural-translation-proxy.你的用户名.workers.dev
```

**重要**：复制这个 URL，后面会用到。

## 第七步：测试部署

```bash
# 替换为你自己的 URL
$url = "https://mural-translation-proxy.你的用户名.workers.dev"

# 测试健康检查
curl "$url/health"

# 测试翻译
curl -X POST "$url/v1/chat/completions" `
  -H "Content-Type: application/json" `
  -d '{
    "messages": [
      {"role": "system", "content": "Translate to Chinese"},
      {"role": "user", "content": "Hello, how are you?"}
    ],
    "stream": false
  }'
```

应该返回类似：
```json
{
  "choices": [
    {
      "message": {
        "content": "你好，你好吗？"
      }
    }
  ]
}
```

## 第八步：更新 iOS 应用

打开 `apps/ios/Core/TranslationConfiguration.swift`，找到这一行：

```swift
private let defaultProxyURL = "https://mural-translation-proxy.workers.dev"
```

替换为你自己的 Workers URL：

```swift
private let defaultProxyURL = "https://mural-translation-proxy.你的用户名.workers.dev"
```

## 第九步：重新编译 iOS 应用

在 macOS 上：

```bash
# 重新生成 Xcode 项目
python3 scripts/generate_project.py

# 在 Xcode 中编译并安装到 iPhone
open apps/ios/Mural.xcodeproj
```

或使用 GitHub Actions 构建 IPA。

## 完成！

现在你的 iOS 应用会默认使用你自己的免费翻译代理服务，无需手动配置 API Key。

## 监控和维护

### 查看使用情况

访问 Cloudflare Dashboard：
https://dash.cloudflare.com/ → Workers & Pages → mural-translation-proxy

可以看到：
- 请求数量
- 错误率
- CPU 时间

### 查看实时日志

```bash
cd workers/translation-proxy
npm run tail
```

### 更新代码

修改 `src/index.ts` 后：

```bash
npm run deploy
```

### 更换 API Key

```bash
npx wrangler secret put OPENAI_API_KEY
# 输入新的 key
```

## 成本控制

### Cloudflare Workers

免费层级完全够用：
- 每天 100,000 请求
- 每请求 10ms CPU 时间
- 全球 CDN 分发

超出后付费：$5/月 = 1000 万请求

### OpenAI API

建议设置用量限制：
1. 访问 https://platform.openai.com/account/limits
2. 设置月度预算上限（例如 $5 或 $10）
3. 启用邮件提醒

### 添加速率限制

如果担心滥用，可以在 Cloudflare Dashboard 中添加 Rate Limiting 规则：

1. 进入你的 Workers 设置
2. 添加 Rate Limiting 规则
3. 例如：每个 IP 每分钟最多 60 请求

## 故障排查

### 部署失败

```bash
# 检查登录状态
npx wrangler whoami

# 重新登录
npx wrangler login
```

### 翻译失败

```bash
# 查看实时日志
npm run tail

# 检查 API Key 是否设置
npx wrangler secret list
```

### OpenAI API 错误

常见问题：
- `insufficient_quota`：账户余额不足或超出限额
- `invalid_api_key`：API key 错误或过期
- `rate_limit_exceeded`：请求过于频繁

解决方法：
1. 检查 OpenAI 账户余额
2. 确认 API key 有效
3. 设置合理的速率限制

## 高级选项

### 使用自定义域名

1. 在 Cloudflare 添加你的域名
2. 在 Workers 设置中添加自定义域名
3. 更新 iOS 应用中的 URL

### 添加 DeepL 作为备用

DeepL 的翻译质量通常更好，且有免费额度：

```bash
# 设置 DeepL API Key
npx wrangler secret put DEEPL_API_KEY
```

修改 `src/index.ts` 增加 DeepL 支持（需要自行实现）。

### 添加缓存

使用 Cloudflare KV 缓存常见翻译：

```bash
# 创建 KV namespace
npx wrangler kv:namespace create TRANSLATIONS

# 在 wrangler.jsonc 中添加绑定
[[kv_namespaces]]
binding = "TRANSLATIONS"
id = "你的_KV_ID"
```

## 安全建议

1. **不要公开分享你的 Workers URL** - 这是你的私人服务
2. **定期更换 API Key** - 增加安全性
3. **监控用量** - 及时发现异常
4. **设置预算限制** - 防止意外高额费用
5. **考虑添加身份验证** - 如果需要与他人分享

## 支持

如有问题，请查看：
- Cloudflare Workers 文档：https://developers.cloudflare.com/workers/
- OpenAI API 文档：https://platform.openai.com/docs/
- 项目 Issues：https://github.com/你的用户名/mural/issues
