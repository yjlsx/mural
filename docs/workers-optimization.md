# Workers 优化功能说明

> 已废弃方案（2026-11-21）：本文仅为旧版代理的历史说明。当前仓库不发布 Workers 服务；请以[产品范围](product-scope.md)和[发布清单](app-store-release.md)为准。

这份文档说明 Cloudflare Workers 翻译代理的优化功能。

## 新增功能

### 1. 速率限制（Rate Limiting）

**位置**：`workers/translation-proxy/src/ratelimit.ts`

**功能**：
- 限制每个 IP 每分钟最多 60 个请求
- 防止滥用和 DDoS 攻击
- 保护 OpenAI API 额度

**响应头**：
```
X-RateLimit-Limit: 60
X-RateLimit-Remaining: 45
X-RateLimit-Reset: 1699999999
```

**超出限制时**：
- HTTP 状态码：429 Too Many Requests
- 响应体：
  ```json
  {
    "error": "Rate limit exceeded",
    "retryAfter": 30
  }
  ```

### 2. 翻译缓存（Translation Cache）

**位置**：`workers/translation-proxy/src/cache.ts`

**功能**：
- 缓存常见翻译，减少 API 调用
- 降低延迟和成本
- LRU 缓存策略

**配置**：
- 最大缓存条目：1000
- 缓存过期时间：24 小时
- 自动清理过期条目

**效果**：
- 命中缓存时延迟 < 10ms
- 不调用 OpenAI API
- 完全免费

### 3. 使用分析（Analytics）

**位置**：`workers/translation-proxy/src/analytics.ts`

**功能**：
- 记录请求统计
- 成功率监控
- Token 使用量
- 成本估算
- 热门语言对

**访问**：
```bash
curl https://你的workers地址/stats
```

**响应示例**：
```json
{
  "totalRequests": 1523,
  "successfulRequests": 1489,
  "failedRequests": 34,
  "successRate": "97.77%",
  "totalTokens": 45690,
  "estimatedCost": "$0.0274",
  "uptime": "3 hours",
  "topLanguagePairs": [
    { "pair": "中文->英语", "count": 456 },
    { "pair": "英语->中文", "count": 389 },
    { "pair": "日语->中文", "count": 234 }
  ]
}
```

### 4. 增强的健康检查

**端点**：`/health`

**功能**：
- API 配置状态
- 服务版本
- 功能列表

**响应示例**：
```json
{
  "status": "ok",
  "timestamp": 1699999999999,
  "version": "1.0.0",
  "apiConfigured": true,
  "features": [
    "chat-completions",
    "streaming",
    "multi-language"
  ]
}
```

### 5. 服务信息端点

**端点**：`/stats`

**功能**：
- 服务基本信息
- 支持的语言列表
- 可用端点列表

## 配置文件改进

### wrangler.toml

**位置**：`workers/translation-proxy/wrangler.toml`

**新增**：
- 开发环境配置
- 生产环境配置
- 可观测性设置
- KV 和 R2 配置模板（可选）

**使用**：
```bash
# 部署到开发环境
wrangler deploy --env dev

# 部署到生产环境
wrangler deploy --env production
```

## 性能优化

### 缓存策略

1. **短文本缓存**
   - 缓存 < 100 字符的翻译
   - 常见短语命中率高
   - 例如："Hello" -> "你好"

2. **LRU 淘汰**
   - 缓存满时删除最少使用的
   - 保留热门翻译

3. **过期策略**
   - 24 小时自动过期
   - 确保翻译质量

### 速率限制策略

**默认限制**：
- 每个 IP：60 请求/分钟
- 适合个人使用

**可调整**：
```typescript
// 修改 src/ratelimit.ts
export const globalRateLimiter = new RateLimiter({
  maxRequests: 120,  // 增加到 120
  windowMs: 60 * 1000,
});
```

**建议**：
- 个人使用：60/分钟
- 小团队：120/分钟
- 企业使用：考虑使用 Cloudflare Rate Limiting 规则

## 成本优化

### 缓存节省

假设：
- 每天 1000 次翻译请求
- 缓存命中率 30%
- OpenAI gpt-4o-mini 成本：$0.00002/次

**不使用缓存**：
- 1000 次 × $0.00002 = $0.02/天
- $0.60/月

**使用缓存**：
- 700 次（70%）× $0.00002 = $0.014/天
- $0.42/月
- **节省 30%**

### 速率限制保护

**防止滥用**：
- 恶意请求被拦截
- 不消耗 OpenAI API 额度
- 保护月度预算

## 监控建议

### 1. 定期检查统计

```bash
# 每天查看一次
curl https://你的workers地址/stats | jq
```

### 2. 设置告警

在 Cloudflare Dashboard 中：
1. Workers → Analytics
2. 设置告警规则：
   - 错误率 > 5%
   - 请求数 > 10000/天
   - CPU 时间 > 50ms

### 3. 成本监控

OpenAI Platform：
1. 设置月度预算上限
2. 启用使用量提醒
3. 定期查看账单

## 故障排查

### 速率限制问题

**问题**：用户报告 429 错误

**解决**：
1. 检查是否正常使用还是滥用
2. 调整速率限制配置
3. 考虑为特定用户增加限额

### 缓存问题

**问题**：翻译不准确或过时

**解决**：
1. 清空缓存：
   ```typescript
   // 在代码中添加清空端点
   if (url.pathname === '/cache/clear') {
     translationCache.clear();
     return Response.json({ success: true });
   }
   ```

2. 减少缓存时间：
   ```typescript
   export const translationCache = new TranslationCache(
     1000,
     12 * 60 * 60 * 1000  // 改为 12 小时
   );
   ```

### 性能问题

**问题**：响应慢

**检查**：
1. Workers 日志：`wrangler tail`
2. OpenAI API 延迟
3. 网络连接

**优化**：
1. 增加缓存大小
2. 使用 Cloudflare 的 CDN 缓存
3. 考虑多 API key 轮询

## 下一步优化

### 短期

1. ✅ 速率限制
2. ✅ 翻译缓存
3. ✅ 使用分析
4. ⏳ 多 API key 支持
5. ⏳ DeepL 备用服务

### 中期

1. **持久化缓存**
   - 使用 Cloudflare KV
   - 跨 Worker 实例共享
   - 更高命中率

2. **智能路由**
   - 根据语言对选择最佳服务
   - DeepL 用于欧洲语言
   - OpenAI 用于其他语言

3. **质量监控**
   - 用户反馈收集
   - 翻译质量评分
   - A/B 测试不同模型

### 长期

1. **边缘缓存**
   - Cloudflare Cache API
   - 全球 CDN 缓存
   - 延迟 < 50ms

2. **机器学习优化**
   - 预测常见翻译
   - 自动预热缓存
   - 个性化建议

3. **企业功能**
   - 多租户支持
   - 自定义术语库
   - 批量翻译 API

---

**这些优化功能已经实现并提交到代码库。**
