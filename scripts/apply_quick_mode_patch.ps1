# Windows PowerShell 脚本：准备 patch 并生成应用指南

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "快速模式 Patch 准备完成" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$patchFile = "patches/add-quick-mode-ui.patch"

if (Test-Path $patchFile) {
    Write-Host "✅ Patch 文件已创建：$patchFile" -ForegroundColor Green
} else {
    Write-Host "❌ 错误：找不到 patch 文件" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Yellow
Write-Host "在 macOS 上应用 Patch" -ForegroundColor Yellow
Write-Host "========================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "1. 将项目传到 macOS（git push 或其他方式）" -ForegroundColor White
Write-Host ""
Write-Host "2. 在 macOS 上运行：" -ForegroundColor White
Write-Host "   chmod +x scripts/apply_quick_mode_patch.sh" -ForegroundColor Cyan
Write-Host "   ./scripts/apply_quick_mode_patch.sh" -ForegroundColor Cyan
Write-Host ""
Write-Host "3. 或手动应用 patch：" -ForegroundColor White
Write-Host "   git apply patches/add-quick-mode-ui.patch" -ForegroundColor Cyan
Write-Host ""
Write-Host "4. 验证和测试：" -ForegroundColor White
Write-Host "   swift test --package-path apps/ios" -ForegroundColor Cyan
Write-Host "   python3 scripts/generate_project.py" -ForegroundColor Cyan
Write-Host "   open apps/ios/Mural.xcodeproj" -ForegroundColor Cyan
Write-Host ""
Write-Host "========================================" -ForegroundColor Yellow
Write-Host "或查看详细改动说明" -ForegroundColor Yellow
Write-Host "========================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "文档：docs/quick-mode-ui-changes.md" -ForegroundColor Cyan
Write-Host ""
