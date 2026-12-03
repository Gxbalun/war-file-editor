# WAR 文件编辑器

在 macOS 上浏览 WAR 目录树，添加、替换和导出文件，或直接编辑包内的文本。新增和修改的条目使用 Stored（不压缩）写入。保存前可查看修改内容，保存时可另存为副本。

从 [v1.5.3 发布页](https://github.com/Gxbalun/war-file-editor/releases/tag/v1.5.3) 下载 App 压缩包。解压后双击「WAR 文件编辑器.app」。发布包适用于运行 macOS 13 或更高版本的 Apple 芯片 Mac。

## 从源码构建

安装 Xcode 或 Xcode 命令行工具，在仓库根目录执行以下命令。生成的 App 位于 `build/WAR 文件编辑器.app`。

```sh
set -e
app="$PWD/build/WAR 文件编辑器.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Sources/Info.plist "$app/Contents/Info.plist"
cp Sources/Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$PWD/build/module-cache" -I Sources/SystemIconv \
  Sources/*.swift -lz -o "$app/Contents/MacOS/WAREditor"
codesign --force --sign - "$app"
```
