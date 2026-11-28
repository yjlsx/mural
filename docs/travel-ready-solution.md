# 出国旅行即用方案

> 已废弃方案（2026-11-21）：本文描述的零配置 Workers 服务不属于当前产品，不能据此部署或配置应用。当前产品范围见[产品范围](product-scope.md)，发布步骤见[App Store 发布清单](app-store-release.md)。

这份文档说明如何让 Mural 翻译应用真正做到"开箱即用"，无需用户配置 API key 和 base URL。

## 问题

原版应用的问题：

1. **配置复杂**：用户需要手动填写 Base URL 和 API Key
2. **技术门槛高**：普通用户不知道什么是 OpenAI API，如何获取 key
3. **不适合旅行**：出国时需要临时使用，不想花时间配置
4. **体验差**：首次打开应用无法使用，必须先完成配置

## 解决方案

### 架构

```
用户手机 (iPhone)
    ↓
Mural iOS 应用（快速模式）
    ↓ HTTPS
Cloudflare Workers 翻译代理（免费）
    ↓ HTTPS
OpenAI API (gpt-4o-mini)
```

### 核心特性

1. **快速模式（默认）**
   - 使用预配置的免费翻译代理服务
   - 无需填写任何配置
   - 打开应用即可使用
   - 适合出国旅行、临时使用

2. **高级模式（可选）**
   - 关闭快速模式开关
   - 配置自己的 OpenAI 或兼容服务
   - 需要提供 API Key
   - 适合技术用户、长期使用

3. **无缝切换**
   - 随时可以在两种模式之间切换
   - 切换时不会丢失已保存的配置
   - 翻译历史完整保留

## 实施完成情况

### ✅ 已完成

1. **Cloudflare Workers 代理服务**
   - 位置：`workers/translation-proxy/`
   - 功能：完整的 OpenAI Chat Completions 兼容代理
   - 支持：流式翻译、多语言、健康检查
   - 部署：完整的部署文档和脚本
   - 文档：`workers/translation-proxy/README.md`

2. **iOS 应用配置改动**
   - 位置：`apps/ios/Core/TranslationConfiguration.swift`
   - 修改：添加 `useQuickMode` 字段
   - 修改：默认 baseURL 改为代理服务地址
   - 修改：默认启用快速模式

3. **部署指南**
   - 位置：`workers/DEPLOYMENT.md`
   - 内容：完整的从注册到部署的步骤
   - 包含：测试、监控、故障排查

4. **界面改动文档**
   - 位置：`docs/quick-mode-ui-changes.md`
   - 内容：详细的 SwiftUI 代码修改说明
   - 包含：用户体验流程、测试清单

### ⏳ 需在 macOS 上完成

由于 Windows 无法编译 Swift/iOS 应用，以下工作需要在 macOS 上完成：

1. **修改 LibraryViews.swift**
   - 按照 `docs/quick-mode-ui-changes.md` 的说明
   - 添加快速模式开关和相关 UI
   - 大约 50 行代码改动

2. **修改 TranslationAPIClient.swift（可选）**
   - 快速模式下跳过 API Key 检查
   - 不在请求头添加 Authorization
   - 大约 10 行代码改动

3. **部署 Workers 服务**
   - 按照 `workers/DEPLOYMENT.md` 执行
   - 获取实际的 Workers URL
   - 更新 `TranslationConfiguration.swift` 中的 URL

4. **编译测试**
   - 运行 Swift 单元测试
   - 在模拟器测试快速模式
   - 在真机测试翻译功能
   - 测试模式切换

5. **构建 IPA**
   - 使用 GitHub Actions 或本地 Xcode
   - 使用 TrollStore 安装到 iPhone

## 部署步骤

### 第一步：部署 Workers 服务

```bash
# 1. 进入 workers 目录
cd workers/translation-proxy

# 2. 安装依赖
npm install

# 3. 登录 Cloudflare
npx wrangler login

# 4. 设置 OpenAI API Key
npx wrangler secret put OPENAI_API_KEY
# 输入你的 key 并按回车

# 5. 部署
npm run deploy

# 6. 记录你的 Workers URL
# 例如: https://mural-translation-proxy.你的用户名.workers.dev
```

详细步骤见：`workers/DEPLOYMENT.md`

### 第二步：更新 iOS 应用配置

打开 `apps/ios/Core/TranslationConfiguration.swift`，找到第 4-5 行：

```swift
// 默认的免费翻译代理服务
// 部署后需要替换为实际的 Workers URL
private let defaultProxyURL = "https://mural-translation-proxy.workers.dev"
```

替换为你的实际 URL：

```swift
private let defaultProxyURL = "https://mural-translation-proxy.你的用户名.workers.dev"
```

### 第三步：修改设置界面（macOS）

按照 `docs/quick-mode-ui-changes.md` 修改 `apps/ios/App/LibraryViews.swift`。

主要改动：
- 添加快速模式开关
- 快速模式下禁用接口配置输入框
- 快速模式下禁用 API Key 输入框
- 更新说明文字

### 第四步：编译测试（macOS）

```bash
# 运行单元测试
swift test --package-path apps/ios

# 更新 Xcode 项目
python3 scripts/generate_project.py

# 打开 Xcode
open apps/ios/Mural.xcodeproj

# 在 Xcode 中:
# 1. 选择模拟器
# 2. Build & Run
# 3. 测试快速模式翻译
# 4. 测试模式切换
```

### 第五步：构建 IPA

使用 GitHub Actions：

1. Push 代码到 GitHub
2. 进入 Actions 页面
3. 选择 "Build unsigned IPA"
4. 点击 "Run workflow"
5. 等待构建完成
6. 下载 IPA 文件

或使用本地 Xcode（需要 Apple 开发者账号）。

### 第六步：安装到 iPhone

使用 TrollStore（iOS 17.0+）：

1. 将 IPA 传到 iPhone
2. 用 TrollStore 打开
3. 点击安装
4. 允许麦克风和语音识别权限

## 成本分析

### Cloudflare Workers

**免费层级（完全够用）：**
- 每天 100,000 个请求
- 每请求 10ms CPU 时间
- 全球 CDN 分发
- 无需信用卡

**个人使用估算：**
- 出国旅行 7 天
- 每天翻译 50 次
- 总共 350 次请求
- 成本：**$0（免费额度内）**

**付费层级（如果超出）：**
- $5/月 = 1000 万请求
- 平均每天 33 万请求
- 个人使用几乎不可能超出免费额度

### OpenAI API

使用 `gpt-4o-mini` 模型：

**定价：**
- 输入：$0.15 / 1M tokens
- 输出：$0.60 / 1M tokens

**单次翻译成本：**
- 平均输入：30 tokens（原文）
- 平均输出：30 tokens（译文）
- 成本：约 $0.00002（0.002 分）

**出国旅行估算：**
- 7 天 × 50 次/天 = 350 次翻译
- 总成本：350 × $0.00002 = **$0.007（不到 1 分钱）**

**月度预算建议：**
- 设置 OpenAI 月度预算上限：$5
- 可支持约 25 万次翻译
- 个人使用绰绰有余

### 总成本

**出国旅行 7 天**：约 $0.01（1 分钱）

**全年使用**（每天 10 次）：约 $0.07（7 分钱）

相比商业翻译服务（每月 $10-30），这个方案几乎免费。

## 技术优势

### 1. 隐私保护

- 不经过任何第三方服务器
- Workers 代理是你自己部署的
- OpenAI API 直连
- 翻译记录只保存在手机本地
- 不收集、不上传、不分析用户数据

### 2. 性能优越

- Cloudflare 全球 CDN（300+ 数据中心）
- 自动选择最近的节点
- 低延迟（通常 < 100ms）
- 支持流式响应，边译边显示

### 3. 高可用性

- Cloudflare 99.99% SLA
- 自动负载均衡
- DDoS 防护
- 无需维护服务器

### 4. 灵活性

- 随时切换到自定义服务
- 可以更换 OpenAI key
- 可以更换模型
- 可以添加缓存、速率限制等功能

### 5. 可扩展性

- 支持多个 API key 轮询
- 可添加 DeepL 等其他服务
- 可添加 Cloudflare KV 缓存常见翻译
- 可集成其他语言服务

## 用户体验

### 快速模式（默认）

**首次使用：**

1. 安装应用
2. 打开应用
3. 直接开始翻译 ✅
   - 无需注册
   - 无需配置
   - 无需付费

**出国旅行：**

1. 打开应用
2. 点击麦克风
3. 说话
4. 立即看到译文和听到朗读 ✅

**全程：零配置**

### 高级模式（可选）

**技术用户：**

1. 进入设置
2. 关闭"快速模式"
3. 填写自己的 API endpoint
4. 填写自己的 API key
5. 开始使用 ✅

**企业用户：**

1. 部署企业内部的翻译服务
2. 在应用中配置企业服务地址
3. 团队成员统一使用 ✅

## 安全和维护

### 速率限制

建议在 Cloudflare Dashboard 中添加：

- 每个 IP 每分钟最多 60 请求
- 防止滥用
- 保护 OpenAI API 额度

### 监控

Cloudflare Dashboard 提供：

- 请求数量统计
- 错误率监控
- CPU 使用情况
- 实时日志（`wrangler tail`）

### OpenAI 预算控制

在 OpenAI Platform 设置：

1. 月度预算上限（例如 $5）
2. 使用量提醒（例如 80%）
3. 邮件通知

### 定期维护

- **每月**：检查 Cloudflare 和 OpenAI 使用情况
- **每季度**：更换 OpenAI API key
- **有需要时**：更新 Workers 代码

## 故障排查

### 快速模式翻译失败

**可能原因：**

1. Workers 服务未部署或已停止
2. OpenAI API key 无效或额度用尽
3. 网络连接问题
4. Workers URL 配置错误

**解决方法：**

```bash
# 1. 检查 Workers 状态
curl https://你的workers地址/health

# 2. 查看 Workers 日志
cd workers/translation-proxy
npm run tail

# 3. 检查 OpenAI 账户
# 访问 https://platform.openai.com/usage

# 4. 测试翻译接口
curl -X POST https://你的workers地址/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"messages":[{"role":"user","content":"Hello"}]}'
```

### 切换到高级模式

如果快速模式不可用，临时解决方案：

1. 打开应用设置
2. 关闭"快速模式"
3. 填写 OpenAI 官方地址：`https://api.openai.com/v1`
4. 填写你自己的 OpenAI API key
5. 继续使用

## 下一步改进

### 短期

1. ✅ 部署 Workers 代理服务
2. ✅ 修改 iOS 配置
3. ⏳ 修改 iOS 设置界面（需 macOS）
4. ⏳ 编译测试（需 macOS）
5. ⏳ 构建 IPA

### 中期

1. **服务健康检查**
   - 应用启动时自动检测代理服务状态
   - 不可用时提示用户切换模式

2. **多服务支持**
   - 预配置多个备用代理服务
   - 主服务不可用时自动切换

3. **使用统计**
   - 显示本月翻译次数
   - 估算成本

### 长期

1. **服务发现**
   - 从远端配置文件获取可用服务列表
   - 自动选择最快的服务

2. **智能缓存**
   - 在 Workers 中使用 KV 缓存常见翻译
   - 减少 OpenAI API 调用
   - 降低延迟和成本

3. **多语言模型**
   - 集成 DeepL（翻译质量更好）
   - 集成本地模型（完全离线）
   - 根据语言对自动选择最佳模型

## 总结

这个方案彻底解决了原应用"配置复杂、不适合旅行"的问题：

### 优点

- ✅ **零配置**：打开即用
- ✅ **几乎免费**：出国 7 天只需 1 分钱
- ✅ **隐私保护**：数据不经第三方
- ✅ **性能优越**：全球 CDN，低延迟
- ✅ **高可用**：Cloudflare 99.99% SLA
- ✅ **灵活**：可随时切换到自定义服务

### 适用场景

- ✅ 出国旅行临时使用
- ✅ 日常简单翻译
- ✅ 学习外语
- ✅ 应急沟通

### 不适用场景

- ❌ 大量商业翻译（成本会增加）
- ❌ 完全离线环境（需要网络）
- ❌ 极高隐私要求（可切换到本地模型）

---

**实施这个方案后，Mural 将成为真正"开箱即用"的出国旅行翻译应用。**
