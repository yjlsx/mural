# iOS 应用快速模式界面改动

> 已废弃方案（2026-11-21）：本文描述的共享 Workers 代理和快速模式不属于当前产品。当前应用是无自营后端的 iOS 客户端；请以[产品范围](product-scope.md)和[发布清单](app-store-release.md)为准。

这份文档说明如何在 iOS 应用中增加"快速模式"功能，让用户无需配置 API Key 即可使用。

## 概述

快速模式特性：
- ✅ 默认启用，使用预配置的翻译代理服务
- ✅ 无需手动配置 API Key 和 Base URL
- ✅ 适合出国旅行等临时使用场景
- ✅ 可切换到高级模式自定义配置

## 修改清单

### 1. TranslationConfiguration.swift (已完成)

位置：`apps/ios/Core/TranslationConfiguration.swift`

已添加：
```swift
// 默认的免费翻译代理服务
private let defaultProxyURL = "https://mural-translation-proxy.workers.dev"

public struct TranslationConfiguration: Codable, Equatable, Sendable {
    // ... 其他字段
    public var useQuickMode: Bool
    
    public init(
        baseURL: String = defaultProxyURL,  // 修改默认值
        // ...
        useQuickMode: Bool = true  // 新增字段
    ) {
        // ...
        self.useQuickMode = useQuickMode
    }
}
```

### 2. LibraryViews.swift (需修改)

位置：`apps/ios/App/LibraryViews.swift`

在 `struct SettingsView: View` 中修改：

#### 2.1 添加状态变量

在第 98 行附近，`@State private var showKey = false` 后面添加：

```swift
@State private var useQuickMode = true
```

#### 2.2 添加快速模式切换 Section

在第 102 行附近，`Form {` 后面，第一个 `Section` 之前添加：

```swift
Section {
    Toggle("快速模式", isOn: Binding(
        get: { model.configuration.useQuickMode },
        set: { value in 
            model.updateConfiguration { $0.useQuickMode = value }
            useQuickMode = value
        }
    ))
} header: {
    Text("使用模式")
} footer: {
    Text(useQuickMode ? 
        "快速模式使用免费的翻译代理服务，无需配置 API Key，适合出国旅行等临时使用场景。关闭后可自定义接口和模型。" : 
        "高级模式允许配置自己的 OpenAI 或兼容服务接口，需要提供 API Key。")
}
```

#### 2.3 禁用快速模式下的输入框

在"接口配置" Section（约第 103-122 行），给 TextField 添加 `.disabled(useQuickMode)`：

```swift
Section {
    TextField("https://api.openai.com/v1", text: configBinding(\.baseURL))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .accessibilityIdentifier("base-url")
        .disabled(useQuickMode)  // 新增
    TextField("模型名称，例如 gpt-4o-mini", text: configBinding(\.model))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityIdentifier("model-name")
        .disabled(useQuickMode)  // 新增
    // ...
} header: {
    Text("接口配置")
} footer: {
    Text(useQuickMode ? 
        "快速模式下使用默认配置，无需手动设置。" :
        "Base URL 填写服务的根地址，例如 https://api.openai.com/v1。应用会自动请求 /chat/completions，也兼容常见的 OpenAI 格式服务。")
}
```

#### 2.4 禁用快速模式下的 API Key 管理

在"API Key" Section（约第 124-145 行），修改输入框和按钮：

```swift
Section {
    Group {
        if showKey {
            TextField("输入 API Key", text: $apiKey)
        } else {
            SecureField("输入 API Key", text: $apiKey)
        }
    }
    .textInputAutocapitalization(.never)
    .autocorrectionDisabled()
    .privacySensitive()
    .accessibilityIdentifier("api-key")
    .disabled(useQuickMode)  // 新增
    HStack {
        Button(showKey ? "隐藏 Key" : "显示 Key") { showKey.toggle() }
            .disabled(useQuickMode)  // 新增
        Spacer()
        Button(hasKey ? "更新 Key" : "保存 Key") { saveKey() }
            .disabled(useQuickMode || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)  // 修改
    }
    if hasKey {
        Button("删除已保存的 Key", role: .destructive) {
            do { try model.removeTranslationKey(); hasKey = false; apiKey = ""; message = "已删除 API Key。" }
            catch { message = error.localizedDescription }
        }
        .disabled(useQuickMode)  // 新增
    }
    if let message { Text(message).font(.footnote).foregroundStyle(MuralColor.secondary) }
} header: {
    Text("API Key")
} footer: {
    Text(useQuickMode ?
        "快速模式下无需配置 API Key。" :
        "Key 只保存在本机钥匙串中，不会写入翻译历史或备份文件。")
}
```

#### 2.5 初始化状态

在 `.onAppear` 修饰符中（约第 173 行），添加初始化：

```swift
.onAppear { 
    hasKey = model.hasTranslationKey
    useQuickMode = model.configuration.useQuickMode  // 新增
}
```

### 3. TranslationAPIClient.swift (可选优化)

位置：`apps/ios/App/TranslationAPIClient.swift`

考虑在快速模式下跳过 API Key 检查，因为代理服务不需要客户端提供 key。

在 `post` 方法中（约第 35 行），修改：

```swift
func post(body: [String: Any], onChunk: @escaping @MainActor (String) -> Void) async throws {
    guard configuration.isValid else { throw APIError.invalidConfiguration }
    
    // 快速模式下跳过 key 检查
    if !configuration.useQuickMode {
        guard let key = credentialReader()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw APIError.missingKey
        }
    }
    
    // ... 其余代码
}
```

在构建请求时：

```swift
request.httpMethod = "POST"
request.setValue("application/json", forHTTPHeaderField: "Content-Type")

// 只有非快速模式才添加 Authorization header
if !configuration.useQuickMode, let key = credentialReader()?.trimmingCharacters(in: .whitespacesAndNewlines) {
    request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
}
```

## 用户体验流程

### 首次使用（快速模式）

1. 用户打开应用
2. 默认启用"快速模式"
3. 直接开始翻译，无需任何配置
4. 接口配置和 API Key 输入框为灰色禁用状态

### 切换到高级模式

1. 用户进入"设置"页面
2. 关闭"快速模式"开关
3. 接口配置和 API Key 输入框变为可编辑
4. 用户可以配置自己的 OpenAI 或兼容服务

### 切换回快速模式

1. 用户打开"快速模式"开关
2. 接口配置自动恢复为默认代理服务
3. API Key 输入框被禁用
4. 已保存的自定义配置会被保留（但不使用）

## 界面文案

### 中文（默认）

- **快速模式**：开关标签
- **使用模式**：Section header
- **快速模式说明**：快速模式使用免费的翻译代理服务，无需配置 API Key，适合出国旅行等临时使用场景。关闭后可自定义接口和模型。
- **高级模式说明**：高级模式允许配置自己的 OpenAI 或兼容服务接口，需要提供 API Key。
- **接口配置说明（快速模式）**：快速模式下使用默认配置，无需手动设置。
- **API Key 说明（快速模式）**：快速模式下无需配置 API Key。

### 未来国际化支持

如需支持英语等其他语言，可在 `Localizable.strings` 中添加：

```
"quick_mode" = "Quick Mode";
"use_mode" = "Mode";
"quick_mode_description" = "Quick Mode uses a free translation proxy service. No API key required. Perfect for travel. Disable to customize your own service.";
"advanced_mode_description" = "Advanced Mode allows you to configure your own OpenAI-compatible service with your API key.";
```

## 技术实现细节

### 配置存储

`useQuickMode` 字段会通过 `TranslationStore` 自动保存到本地：
- 使用 `UserDefaults` 或 Core Data
- 应用重启后保持用户的选择

### 配置切换逻辑

```swift
// 用户关闭快速模式
model.updateConfiguration { config in
    config.useQuickMode = false
    // baseURL 和 model 保持当前值（可能是用户之前的自定义配置）
}

// 用户开启快速模式
model.updateConfiguration { config in
    config.useQuickMode = true
    config.baseURL = defaultProxyURL
    // model 保持不变，代理服务会使用 gpt-4o-mini
}
```

### API Key 处理

- 快速模式：不读取、不发送 API Key
- 高级模式：从 Keychain 读取并在请求中附带
- 切换模式：不删除已保存的 Key

## 测试清单

在 macOS/Xcode 上测试以下场景：

- [ ] 首次安装，默认快速模式启用
- [ ] 快速模式下，接口配置为灰色禁用
- [ ] 快速模式下，API Key 输入框为灰色禁用
- [ ] 快速模式下，可以成功翻译
- [ ] 关闭快速模式，输入框变为可编辑
- [ ] 高级模式下，可以配置自定义接口
- [ ] 切换回快速模式，恢复默认配置
- [ ] 已保存的自定义 API Key 不会被删除
- [ ] 应用重启后，模式选择被保持

## Windows 编译限制

由于 Windows 无法编译 Swift/iOS 应用，上述修改需要在 macOS 上完成：

1. 在 macOS 上打开项目
2. 按照本文档修改 `LibraryViews.swift`
3. 运行 `swift test --package-path apps/ios` 确保无编译错误
4. 运行 `python3 scripts/generate_project.py` 更新 Xcode 项目
5. 在 Xcode 中构建并测试
6. 提交代码或使用 GitHub Actions 构建 IPA

## 后续改进

1. **自动检测**：首次启动时测试代理服务是否可用，不可用时提示用户切换到高级模式
2. **服务状态**：在设置页面显示当前使用的服务状态（正常/异常）
3. **流量统计**：显示当前月度翻译次数（需要代理服务支持）
4. **多服务支持**：预配置多个可选的免费代理服务
5. **服务发现**：从远端配置文件自动更新可用的代理服务列表
