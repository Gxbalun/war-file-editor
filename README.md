# WAR 文件编辑器

在 macOS 上打开 `.war`，浏览包内目录，添加或替换 JAR、修改配置文件，也可以单独导出条目。**新增和修改的文件以 ZIP Stored（不压缩，方法 0）写入**，适合需要以 Stored 方式打包的嵌套 JAR。应用会保留未修改条目的压缩方式，并在保存新 WAR 前校验条目和整包完整性。

[下载 macOS App（Apple 芯片）](https://github.com/Gxbalun/war-file-editor/releases/latest)

## 安装

1. 在发布页的 **Assets** 下下载 `WAR-File-Editor-…-macOS-arm64.zip`。
2. 解压 ZIP，将「WAR 文件编辑器.app」移到「应用程序」文件夹并打开。

当前预编译包适用于 **Apple 芯片 Mac，系统要求 macOS 13 或更高版本**。发布包使用临时签名，首次打开时 macOS 可能提示无法验证开发者。确认文件来自本仓库的发布页后，可参考 [Apple 的打开说明](https://support.apple.com/zh-cn/102445)。

## 使用

### 浏览目录、添加和替换文件

点击「打开…」选择 WAR，也可将 WAR 拖到启动界面。左侧按目录层级显示条目、大小和压缩方式，搜索框按文件名或包内路径筛选。选中文件后可在右侧导出、编辑或替换。

![WAR 文件编辑器主窗口，左侧显示目录树和压缩方式，右侧显示所选文件的操作](docs/screenshots/archive-browser.png)

- **添加单个文件**。选中目标目录，点击「添加文件…」，确认含文件名的包内路径，例如 `WEB-INF/lib/example.jar`。
- **替换同路径文件**。选中包内原条目，点击「替换文件…」选择本地文件。替换结果沿用原来的包内路径。
- **批量导入**。在「添加文件…」中多选文件或文件夹，也可以直接拖到目录树的目标文件夹。导入清单会列出目标路径，同名项默认跳过，可逐项改为替换。
- **导出条目**。选中文件后点击「导出所选文件…」，也可用右键菜单。文件有待保存修改时，导出的是待保存内容。

### 编辑文本、查找替换和转换格式

双击 YAML、Properties、XML、JSON 等文本条目，或选中文件后点击「编辑文本…」。编辑器支持调整窗口大小、行号和查找替换，可编辑 **2 MiB 以内**的文本。

![文本编辑窗口正在查找并替换 YAML 中的端口，并显示保存编码和换行选项](docs/screenshots/text-editor.png)

- 打开时自动识别编码。保存时可选 UTF-8（含或不含 BOM）、UTF-16、GB18030、GBK、Big5 等编码，以及 LF、CRLF、CR 或保留已有混合换行。
- 按 `⌘F` 查找，`⌘G` 和 `⇧⌘G` 跳到下一处和上一处。按 `⌥⌘F` 打开替换栏，可替换一处或全部替换。
- 点击「应用修改」或在编辑窗口按 `⌘S`，将这次编辑加入待保存列表。回到主窗口后，点击「保存 WAR…」写入归档。

### 检查修改并另存 WAR

保存前可查看新增、替换和编辑的条目及其压缩方式。选中文本条目可查看差异，也可逐项撤销。默认文件名带 `-modified` 后缀。需要保留部署文件名时，勾选「保留原文件名」，再选择另一个目录保存。

![保存前检查列出新增和编辑的条目、Stored 写入方式以及端口修改前后的差异](docs/screenshots/save-review.png)

如需在终端核对输出，将下面的归档路径和条目路径换成自己的。第一条命令的 `Method` 列应显示 `Stored`，第二条命令检查整包完整性。

```sh
unzip -lv demo-modified.war WEB-INF/lib/example.jar
unzip -tq demo-modified.war
```

应用支持单卷、未加密的 WAR。修改已签名的内容可能导致原归档签名校验失败。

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

## 反馈与许可证

欢迎在 [Issues](https://github.com/Gxbalun/war-file-editor/issues) 提交问题或建议。报告问题时，可附上 macOS 版本、App 版本、操作步骤和完整报错。

项目采用 [MIT 许可证](LICENSE)。
