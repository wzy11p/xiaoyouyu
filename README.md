# 小游鱼 · 操作记录器

小游鱼帮剪辑师回看刚才在剪映里做了什么。选定一个工程窗口并点「开始记录」，切回去正常剪片。结束后可以按时间查看记录。所有记录留在本机。

## 下载

在仓库的 [Releases](../../releases) 找到对应的平台，解压后打开应用。

| 平台 | 下载文件 | 系统 |
| --- | --- | --- |
| Mac | `Xiaoyouyu-macOS-arm64.zip` | Apple 芯片，macOS 14 或更新版本 |
| Windows 预览版 | `Xiaoyouyu-Windows-x64.zip` | Windows x64，需要 .NET Framework 4.8。Windows 11 已内置 |

Windows 版双击 `Xiaoyouyu.exe`。在小游鱼里点「读取窗口」、选中剪映、点「开始记录」。切出所选窗口时暂停。结束后点「回看本次记录」，可在同一文件夹取得 `events.jsonl`。Windows 默认只写文字，勾选截图后才尝试保存操作后的窗口画面。切换剪映工程时，结束并重新选定窗口。

Mac 版支持选定剪映以及一份 Word 或 WPS 剧本，macOS 会要求录屏授权。记录保存在应用旁的「试剪记录」目录。Windows 预览版先覆盖剪映窗口，记录保存在本机应用数据目录，软件里可直接打开。

日志里的点击、拖动或撤销快捷键表示实际观察到的输入。用于精确复现的剪映片段 ID 和时间线参数仍在验证中。

## 从源码构建

- **Mac** 在装有 Xcode 命令行工具的 Apple 芯片 Mac 上运行 `bash macOS/build.sh`。
- **Windows** 在装有 .NET SDK 的 Windows x64 上运行 `powershell -File Windows/build.ps1`。构建会运行记录、操作分类和启动状态检查。

两个构建脚本均将对应 ZIP 写入 `dist`。预览包供试用，Mac 包使用本地临时签名，Windows 程序暂未签名。

## 许可证

源码采用 [MIT 许可证](LICENSE)。
