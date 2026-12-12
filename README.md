# PicBench

[![CI](https://github.com/data-joke/picbench/actions/workflows/ci.yml/badge.svg)](https://github.com/data-joke/picbench/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/data-joke/picbench)](https://github.com/data-joke/picbench/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

开源免费的 Mac 图片工具箱：看图、截图标注、贴图、GIF 录制、长截图、OCR、批量处理。原生 Swift，零第三方依赖。

## 下载

**[下载 PicBench.dmg](https://github.com/data-joke/picbench/releases/latest/download/PicBench.dmg)** · [所有版本](https://github.com/data-joke/picbench/releases)

支持 macOS 14 及以上，Apple Silicon 与 Intel。

1. 打开 `PicBench.dmg`，把 `PicBench.app` 拖进「Applications」。
2. 首次打开若提示「无法验证」，到 系统设置 → 隐私与安全性 点「仍要打开」（或在终端执行 `xattr -dr com.apple.quarantine /Applications/PicBench.app`）。
3. 首次启动会引导授权「屏幕录制」（截图、GIF 录制、长截图需要）；PicBench 是菜单栏应用，没有 Dock 图标，从屏幕右上角的状态栏图标菜单打开文件、设置或退出。

## 功能

- **看图**：滚轮缩放、拖动、双击适应窗口，长图模式，旋转 / 翻转 / 全屏，文件夹与缩略图浏览，EXIF 与取色。
- **截图标注**：`⌃⌘S` 框选（窗口吸附、放大镜），选区下方工具条直接画箭头、框、文字、马赛克、序号等，点「✓ 确定」/ `⏎` 自动复制到剪贴板。
- **贴图**：`⌥P` 把图片钉在屏幕最上层，可缩放、调透明度、鼠标穿透，点选后按 `Esc` 关闭。
- **GIF 录制**：`⌃⌘G` 框选即录，帧率和尺寸可设置，菜单栏红色按钮一键停止，完成后自动复制到剪贴板。
- **长截图 / OCR**：`⌃⌘L` 滚动拼接长图；`⇧⌘T` 划选图片文字（松手自动复制），`⌃⌘T` 全局截屏直接框选识字并复制，`⌥⌘T` 打开全文识别面板。
- **编辑与导出**：裁剪、调整、水印，导出 PNG / JPEG / HEIC / TIFF / PDF；`⇧⌘B` 批量转换、缩放、水印、重命名。
- **开机自启动**：设置 → 交互 里可开启，同步显示在系统的「登录项」中。

## 常用快捷键

| 操作 | 按键 | 操作 | 按键 |
|---|---|---|---|
| 截图 | `⌃⌘S` | GIF 录制 | `⌃⌘G` |
| 滚动长截图 | `⌃⌘L` | 贴图（当前图片 / 剪贴板） | `⌥P` / `⌃⌘P` |
| 划选图片文字 OCR | `⇧⌘T` | 全局截屏直接识字 | `⌃⌘T` |
| 全文 OCR 面板 | `⌥⌘T` | 导出 / 批量处理 | `⇧⌘E` / `⇧⌘B` |
| 长图模式 | `W` | 适应窗口 / 实际大小 | `0` / `1` |
| 复制图像 / 复制路径 | `⌘C` / `⇧⌘C` | 裁剪 / 调整大小 | `⇧⌘K` / `⇧⌘R` |

完整列表见状态栏菜单「快捷键说明」；截图快捷键可在 设置 → 快捷键 修改。

## 从源码构建

需要 macOS 14+ 与 Xcode 16（或 Command Line Tools，Swift 6）。

```bash
swift build -c release
Scripts/make-app.sh      # 生成 dist/PicBench.app（universal）
swift run PicTestRunner   # 单元测试
```

## 反馈

问题与建议请提 [Issue](https://github.com/data-joke/picbench/issues)。更新记录见 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

[MIT](LICENSE)
