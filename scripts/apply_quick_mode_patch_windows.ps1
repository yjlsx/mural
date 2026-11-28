# PowerShell script to apply quick mode UI patch
# This runs on Windows but the resulting Swift code will be compiled on macOS/GitHub Actions

$ErrorActionPreference = "Stop"

Write-Host "Applying Quick Mode UI patch to LibraryViews.swift..." -ForegroundColor Cyan

$filePath = "apps/ios/App/LibraryViews.swift"
$content = Get-Content $filePath -Raw

# Check if already patched
if ($content -match "useQuickMode") {
    Write-Host "✅ Quick Mode UI is already applied!" -ForegroundColor Green
    exit 0
}

# Read the entire file as lines
$lines = Get-Content $filePath

# Find the SettingsView struct
$settingsViewLine = -1
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match "struct SettingsView.*View") {
        $settingsViewLine = $i
        break
    }
}

if ($settingsViewLine -eq -1) {
    Write-Host "❌ Could not find SettingsView struct" -ForegroundColor Red
    exit 1
}

Write-Host "Found SettingsView at line $settingsViewLine" -ForegroundColor Yellow

# Build the new file
$newLines = @()

# Copy everything before SettingsView
for ($i = 0; $i -lt $settingsViewLine; $i++) {
    $newLines += $lines[$i]
}

# Add the modified SettingsView
$newLines += 'struct SettingsView: View {'
$newLines += '    @ObservedObject var model: TranslationViewModel'
$newLines += '    @Environment(\.dismiss) private var dismiss'
$newLines += '    @State private var apiKey = ""'
$newLines += '    @State private var hasKey = false'
$newLines += '    @State private var message: String?'
$newLines += '    @State private var showKey = false'
$newLines += '    @State private var useQuickMode = true'
$newLines += ''
$newLines += '    var body: some View {'
$newLines += '        NavigationStack {'
$newLines += '            Form {'
$newLines += '                Section {'
$newLines += '                    Toggle("快速模式", isOn: Binding('
$newLines += '                        get: { model.configuration.useQuickMode },'
$newLines += '                        set: { value in'
$newLines += '                            model.updateConfiguration { $0.useQuickMode = value }'
$newLines += '                            useQuickMode = value'
$newLines += '                        }'
$newLines += '                    ))'
$newLines += '                } header: {'
$newLines += '                    Text("使用模式")'
$newLines += '                } footer: {'
$newLines += '                    Text(useQuickMode ?'
$newLines += '                        "快速模式使用免费的翻译代理服务，无需配置 API Key，适合出国旅行等临时使用场景。关闭后可自定义接口和模型。" :'
$newLines += '                        "高级模式允许配置自己的 OpenAI 或兼容服务接口，需要提供 API Key。")'
$newLines += '                }'
$newLines += ''
$newLines += '                Section {'
$newLines += '                    TextField("https://api.openai.com/v1", text: configBinding(\.baseURL))'
$newLines += '                        .textInputAutocapitalization(.never)'
$newLines += '                        .autocorrectionDisabled()'
$newLines += '                        .keyboardType(.URL)'
$newLines += '                        .accessibilityIdentifier("base-url")'
$newLines += '                        .disabled(useQuickMode)'
$newLines += '                    TextField("模型名称，例如 gpt-4o-mini", text: configBinding(\.model))'
$newLines += '                        .textInputAutocapitalization(.never)'
$newLines += '                        .autocorrectionDisabled()'
$newLines += '                        .accessibilityIdentifier("model-name")'
$newLines += '                        .disabled(useQuickMode)'
$newLines += '                    HStack(spacing: 8) {'
$newLines += '                        Image(systemName: model.configuration.isValid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")'
$newLines += '                            .foregroundStyle(model.configuration.isValid ? .green : .orange)'
$newLines += '                        Text(model.configuration.isValid ? "接口地址格式有效" : "请检查接口地址和模型名称")'
$newLines += '                            .font(.footnote)'
$newLines += '                    }'
$newLines += '                } header: {'
$newLines += '                    Text("接口配置")'
$newLines += '                } footer: {'
$newLines += '                    Text(useQuickMode ?'
$newLines += '                        "快速模式下使用默认配置，无需手动设置。" :'
$newLines += '                        "Base URL 填写服务的根地址，例如 https://api.openai.com/v1。应用会自动请求 /chat/completions，也兼容常见的 OpenAI 格式服务。")'
$newLines += '                }'
$newLines += ''
$newLines += '                Section {'
$newLines += '                    Group {'
$newLines += '                        if showKey {'
$newLines += '                            TextField("输入 API Key", text: $apiKey)'
$newLines += '                        } else {'
$newLines += '                            SecureField("输入 API Key", text: $apiKey)'
$newLines += '                        }'
$newLines += '                    }'
$newLines += '                    .textInputAutocapitalization(.never)'
$newLines += '                    .autocorrectionDisabled()'
$newLines += '                    .privacySensitive()'
$newLines += '                    .accessibilityIdentifier("api-key")'
$newLines += '                    .disabled(useQuickMode)'
$newLines += '                    HStack {'
$newLines += '                        Button(showKey ? "隐藏 Key" : "显示 Key") { showKey.toggle() }'
$newLines += '                            .disabled(useQuickMode)'
$newLines += '                        Spacer()'
$newLines += '                        Button(hasKey ? "更新 Key" : "保存 Key") { saveKey() }'
$newLines += '                            .disabled(useQuickMode || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)'
$newLines += '                    }'
$newLines += '                    if hasKey {'
$newLines += '                        Button("删除已保存的 Key", role: .destructive) {'
$newLines += '                            do { try model.removeTranslationKey(); hasKey = false; apiKey = ""; message = "已删除 API Key。" }'
$newLines += '                            catch { message = error.localizedDescription }'
$newLines += '                        }'
$newLines += '                        .disabled(useQuickMode)'
$newLines += '                    }'
$newLines += '                    if let message { Text(message).font(.footnote).foregroundStyle(MuralColor.secondary) }'
$newLines += '                } header: {'
$newLines += '                    Text("API Key")'
$newLines += '                } footer: {'
$newLines += '                    Text(useQuickMode ?'
$newLines += '                        "快速模式下无需配置 API Key。" :'
$newLines += '                        "Key 只保存在本机钥匙串中，不会写入翻译历史或备份文件。")'
$newLines += '                }'
$newLines += ''
$newLines += '                Section {'
$newLines += '                    Button {'
$newLines += '                        model.testConnection()'
$newLines += '                    } label: {'
$newLines += '                        HStack {'
$newLines += '                            Label("测试翻译接口", systemImage: "bolt.horizontal.circle")'
$newLines += '                            Spacer()'
$newLines += '                            if model.isTestingConnection { ProgressView().controlSize(.small) }'
$newLines += '                        }'
$newLines += '                    }'
$newLines += '                    .disabled(model.isTestingConnection)'
$newLines += '                    if let notice = model.noticeMessage {'
$newLines += '                        Text(notice).font(.footnote).foregroundStyle(.green)'
$newLines += '                    }'
$newLines += '                    if let error = model.errorMessage {'
$newLines += '                        Text(error).font(.footnote).foregroundStyle(.red)'
$newLines += '                    }'
$newLines += '                } footer: {'
$newLines += '                    Text("只发送一条最小测试请求，不会保存到翻译历史。")'
$newLines += '                }'
$newLines += ''
$newLines += '                SpeechSettingsSection(model: model)'
$newLines += ''
$newLines += '                Section("关于") {'
$newLines += '                    LabeledContent("应用版本", value: "Mural 中文翻译版 1.0")'
$newLines += '                    Text("支持实时语音识别、流式翻译、文字翻译、朗读和本地历史记录。")'
$newLines += '                        .font(.footnote)'
$newLines += '                        .foregroundStyle(MuralColor.secondary)'
$newLines += '                }'
$newLines += '            }'
$newLines += '            .scrollContentBackground(.hidden)'
$newLines += '            .background(MuralColor.cream)'
$newLines += '            .navigationTitle("设置")'
$newLines += '            .navigationBarTitleDisplayMode(.inline)'
$newLines += '            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }'
$newLines += '        }'
$newLines += '        .onAppear {'
$newLines += '            hasKey = model.hasTranslationKey'
$newLines += '            useQuickMode = model.configuration.useQuickMode'
$newLines += '        }'
$newLines += '    }'
$newLines += ''
$newLines += '    private func configBinding(_ keyPath: WritableKeyPath<TranslationConfiguration, String>) -> Binding<String> {'
$newLines += '        Binding('
$newLines += '            get: { model.configuration[keyPath: keyPath] },'
$newLines += '            set: { value in model.updateConfiguration { $0[keyPath: keyPath] = value } }'
$newLines += '        )'
$newLines += '    }'
$newLines += ''
$newLines += '    private func saveKey() {'
$newLines += '        do {'
$newLines += '            try model.saveTranslationKey(apiKey)'
$newLines += '            apiKey = ""'
$newLines += '            hasKey = true'
$newLines += '            message = "已安全保存 API Key。"'
$newLines += '        } catch { message = error.localizedDescription }'
$newLines += '    }'
$newLines += '}'

# Find the end of SettingsView and copy the rest
$inSettingsView = $false
$braceCount = 0
$settingsViewEndLine = -1

for ($i = $settingsViewLine; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    
    if ($line -match "struct SettingsView") {
        $inSettingsView = $true
    }
    
    if ($inSettingsView) {
        $openBraces = ([regex]::Matches($line, '\{').Count)
        $closeBraces = ([regex]::Matches($line, '\}').Count)
        $braceCount += $openBraces - $closeBraces
        
        if ($braceCount -eq 0 -and $i -gt $settingsViewLine) {
            $settingsViewEndLine = $i
            break
        }
    }
}

if ($settingsViewEndLine -eq -1) {
    Write-Host "❌ Could not find end of SettingsView struct" -ForegroundColor Red
    exit 1
}

Write-Host "Found SettingsView end at line $settingsViewEndLine" -ForegroundColor Yellow

# Copy everything after SettingsView
for ($i = $settingsViewEndLine + 1; $i -lt $lines.Count; $i++) {
    $newLines += $lines[$i]
}

# Write the new file
$newLines | Out-File -FilePath $filePath -Encoding UTF8

Write-Host "✅ Successfully applied Quick Mode UI patch!" -ForegroundColor Green
Write-Host ""
Write-Host "Changes made:" -ForegroundColor Cyan
Write-Host "  - Added @State private var useQuickMode property"
Write-Host "  - Added Quick Mode toggle section at top of settings"
Write-Host "  - Disabled Base URL and Model fields when Quick Mode is on"
Write-Host "  - Disabled API Key fields when Quick Mode is on"
Write-Host "  - Updated footer text based on Quick Mode status"
Write-Host "  - Initialize useQuickMode in onAppear"
Write-Host ""
Write-Host "⚠️  Note: This file needs to be compiled with Xcode on macOS" -ForegroundColor Yellow
Write-Host "   Or use GitHub Actions to build the IPA automatically" -ForegroundColor Yellow
