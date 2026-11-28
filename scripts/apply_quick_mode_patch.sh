#!/bin/bash
# 在 macOS 上应用快速模式界面 patch

set -e

echo "应用快速模式界面改动..."

cd "$(dirname "$0")/.."

if [ ! -f "patches/add-quick-mode-ui.patch" ]; then
    echo "错误：找不到 patch 文件"
    exit 1
fi

# 检查是否有未提交的改动
if ! git diff-index --quiet HEAD -- apps/ios/App/LibraryViews.swift 2>/dev/null; then
    echo "警告：LibraryViews.swift 有未提交的改动"
    echo "建议先提交或暂存现有改动"
    read -p "继续？(y/n) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        exit 1
    fi
fi

# 应用 patch
if git apply --check patches/add-quick-mode-ui.patch 2>/dev/null; then
    git apply patches/add-quick-mode-ui.patch
    echo "✅ Patch 应用成功"
else
    echo "❌ Patch 应用失败，尝试手动合并..."
    git apply --reject patches/add-quick-mode-ui.patch 2>&1 || true
    echo ""
    echo "请检查 apps/ios/App/LibraryViews.swift.rej 文件"
    echo "并手动应用改动"
    exit 1
fi

# 验证语法
echo ""
echo "验证 Swift 语法..."
if command -v swift &> /dev/null; then
    if swift -frontend -typecheck apps/ios/App/LibraryViews.swift 2>&1 | grep -q "error:"; then
        echo "❌ Swift 语法错误"
        exit 1
    else
        echo "✅ Swift 语法正确"
    fi
else
    echo "⚠️  未找到 swift 命令，跳过语法检查"
fi

# 更新 Xcode 项目
echo ""
echo "更新 Xcode 项目..."
if [ -f "scripts/generate_project.py" ]; then
    python3 scripts/generate_project.py
    echo "✅ Xcode 项目已更新"
else
    echo "⚠️  未找到 generate_project.py"
fi

echo ""
echo "=========================================="
echo "快速模式界面改动已应用！"
echo "=========================================="
echo ""
echo "下一步："
echo "1. 运行测试：swift test --package-path apps/ios"
echo "2. 打开 Xcode：open apps/ios/Mural.xcodeproj"
echo "3. 在模拟器测试快速模式开关"
echo ""
