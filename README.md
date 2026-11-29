# PicBench

> 开源免费的 Mac 图片工作台：看图 · 截图标注 · 贴图 · GIF 录制 · 批量处理。原生 Swift（SwiftUI + AppKit + Vision），非 Electron，零第三方依赖。
>
> An open-source, native image workbench for macOS: viewer, screenshot & annotation, floating pins, GIF recording and batch processing — SwiftUI + AppKit, no third-party dependencies.

[![CI](https://github.com/data-joke/picbench/actions/workflows/ci.yml/badge.svg)](https://github.com/data-joke/picbench/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/data-joke/picbench)](https://github.com/data-joke/picbench/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)

PicBench 的前身是 PicWorkbench（v0.14 及更早版本），从 1.0.0 起更名为 PicBench。

## 功能

- **看图**：滚轮以鼠标位置为中心缩放、拖动惯性、双击 100% ↔ 适应窗口、长图模式（`W`）、旋转 / 翻转、全屏、文件夹浏览与缩略图条、EXIF / 元数据、取色器（`⌘+点击` 复制 HEX）、主色板提取。
- **截图与标注**：`⌃⌘S` 框选截图（窗口吸附、放大镜、尺寸标签、多屏），选区下方工具条直接标注——箭头 / 矩形 / 椭圆 / 直线 / 画笔 / 记号笔 / 文字 / 马赛克 / 高亮 / 序号 / 气泡 / 橡皮擦；定格画面所见即所得；支持样式模板、多选、层级调整、撤销重做。
- **贴图**：把截图或当前图片钉在屏幕最上层（`⌥P` / `⌃⌘P`），可缩放平移、透明度、鼠标穿透、贴图内标注；点选贴图后按 `Esc` / `Delete` 关闭。
- **GIF 录制**：`⌃⌘G` 框选即录，帧率（5–30 fps）与最大宽度（480–1440 px）可设置，静止画面自动合并帧，菜单栏红色按钮一键停止，完成后自动复制到剪贴板。
- **滚动长截图 / OCR**：`⌃⌘L` 滚动拼接长图；`⇧⌘T` 本地 OCR 识别中英文（可自动复制）。
- **编辑与导出**：裁剪、调整大小、亮度 / 对比 / 饱和 / 色温 / 锐化，文字 / Logo 水印，导出 PNG / JPEG / HEIC / TIFF / PDF（含预设：公众号正文、封面、小红书、网页），文件名模板。
- **批量处理**：`⇧⌘B` 对整个文件夹做格式转换、限制长边、批量水印、重命名。
- **其它**：A/B 对比（可拖分割线）、Quick Access 浮层、菜单栏常驻（无 Dock 图标）、中英双语界面。

明确不做：MP4 / MOV 录屏、持久化截图历史图库、自动更新、跨屏合成单张截图。

## 下载与安装

- 最新版本：[Releases](https://github.com/data-joke/picbench/releases/latest)
- 直接下载：[PicBench.zip](https://github.com/data-joke/picbench/releases/latest/download/PicBench.zip)（通用二进制，支持 Apple Silicon 与 Intel）

```
1. 下载并解压 PicBench.zip，把 PicBench.app 拖到「应用程序」文件夹。
2. 可选：核对完整性  shasum -a 256 -c PicBench.zip.sha256
3. 首次打开见下方「Gatekeeper 提示」。
4. PicBench 是菜单栏应用：没有 Dock 图标，启动后从屏幕右上角的状态栏图标菜单打开文件、设置或退出。
```

系统要求：macOS 14 Sonoma 或更高版本。截图、GIF 录制和长截图需要「屏幕录制」权限（首次使用时按提示到 系统设置 → 隐私与安全性 授权）；全局快捷键不需要「辅助功能」权限。

### Gatekeeper 提示

发布包由 GitHub Actions 构建并做 ad-hoc 签名，没有 Apple Developer ID 签名与公证，因此首次打开会提示「无法验证“PicBench”」或「Apple 无法验证其是否包含可能危害 Mac 安全的软件」。任选一种方式放行：

- macOS 15 及以上：打开 系统设置 → 隐私与安全性，在「安全性」下方点「仍要打开」。
- macOS 14：在「应用程序」里右键 `PicBench.app` → 打开。
- 或在终端执行：`xattr -dr com.apple.quarantine /Applications/PicBench.app`

请只从本项目的 GitHub Releases 下载，并用 `.sha256` 文件核对。

### 从 PicWorkbench 升级

首次启动 PicBench 会自动把旧版 PicWorkbench 的设置、快捷键、最近文件和贴图迁移过来，无需手动操作；因应用标识变化，需要重新授权一次「屏幕录制」。确认一切正常后可以直接删除旧的 PicWorkbench.app。

## 快速上手

1. 打开图片：状态栏菜单 →「打开文件… / 打开文件夹…」，或直接把图片 / 文件夹拖进主窗口，或在 Finder 里把 PicBench 设为图片的默认打开方式。
2. 截图：`⌃⌘S` 框选，在选区下方工具条上选工具直接标注，`⏎` 完成（默认动作可在 设置 → 交互 修改：贴图 / 编辑 / 复制）。
3. 贴图：`⌥P` 把当前图片钉在屏幕上；`⌃⌘P` 贴剪贴板里的图片。
4. GIF：`⌃⌘G` 框选后按 `⏎` 开始，点菜单栏红色按钮或控制条「停止」结束，GIF 自动复制到剪贴板。

### 快捷键

```
滚轮            缩放（鼠标锚点）      ←/→        上一张/下一张
左键拖动        平移（惯性）          ↑/↓/+/-    缩放
双击            100% ↔ 适应窗口       0 / 1      适应窗口 / 实际大小
W              长图模式（适应宽度+滚轮，Esc/W 退出）
R / L          右旋 / 左旋           X / Y      水平 / 垂直翻转
F              全屏                  Esc        取消标注/裁剪/长图 → 退全屏 → 清空
Space/⇧Space   下一张 / 上一张（标注模式下 Space 不翻页）   Delete     删除标注元素 / 删除文件
⌘C / ⌘V        复制图像 / 粘贴        ⇧⌘C        复制文件路径
⌘Z / ⇧⌘Z       撤销 / 重做（标注模式自动作用于标注）
⌘S / ⇧⌘E       存储副本 / 导出（含 PDF）  ⇧⌘B       批量处理
⇧⌘K / ⇧⌘R      裁剪 / 调整大小
⇧⌘T            OCR 识别文字           ⌃⌘S       屏幕截图（默认；设置→快捷键可改）
⌃⌘G            GIF 录制（框选→录制→预览）  ⌃⌘L   滚动长截图（选区→滚动→追加/完成）
⌃⌘P            贴图剪贴板（图片/GIF 首帧）
⌥P             贴图置顶（原位悬浮，左上角悬停控制；点选贴图后 Esc / Delete 关闭）   ⌘I   元数据面板
菜单「文件」    全屏截图 / 重复上次截图 / 延时截图（倒计时）
设置→快捷键     录制新的截图快捷键（默认 ⌃⌘S；被其他应用独占时红字提示）

【截图遮罩内】（框选后）
工具条 / 数字键  选择标注工具（箭头/矩形/…/橡皮擦；再点一次当前工具 = 回到选择工具）
⏎ / 双击        完成 = 截图默认动作（贴图 / 编辑 / 复制）
⌘C / ⌘S         复制截图 / 保存截图        ⌘Z / ⇧⌘Z  撤销 / 重做标注
Esc             取消整次截图                拖边线/句柄  移动 / 缩放选区（标注锚定不动）
⌘+点击         复制该点 HEX 颜色（悬停信息条显示 HEX/RGB/坐标）

【标注模式内】
1-9 / 0 / E    切换工具（箭头/矩形/椭圆/直线/画笔/记号笔/文字/马赛克/高亮/序号/橡皮擦）
C              气泡标注
Shift+拖拽     正方形 / 正圆 / 45° 直线
Shift+点击     多选（⌘A 全选；组移动/删除/改样式）
⌘C / ⌘V        复制 / 粘贴标注对象（跨图可用）   ⌥拖拽  再制
双击文字/序号/气泡  就地编辑          回车换行    ⌘↩ 确认 · Esc 取消
⏎             完成标注：复制含标注图像并退出
] / [          选中元素置顶 / 置底      ⌥] / ⌥[   上移 / 下移一层
属性条「换行」  文字自动软换行（宽度可调，输入框所见即所得）
属性条         虚线 / 箭头三态 / 文字底色 / 序号起始值
```

英文界面：设置 → 外观 → 界面语言，即时切换（系统标准菜单重启后生效）。

### 支持格式

查看：JPG · PNG（含动图）· GIF · WebP · AVIF · HEIC · TIFF · BMP · SVG（QuickLook 栅格化）
导出：PNG · JPEG · HEIC · TIFF · PDF（WebP 取决于系统编码器，UI 自动置灰不可用项）

## 从源码构建

环境：macOS 14+，Xcode 16+ 或 Command Line Tools（Swift 6.0+），`python3`（国际化检查脚本）。

```bash
git clone https://github.com/data-joke/picbench.git
cd picbench
swift build -c release                # 或 swift run PicBench 直接运行
Scripts/make-app.sh                   # 组装 dist/PicBench.app（默认通用二进制 arm64 + x86_64）
PB_ARCHS=native Scripts/make-app.sh   # 只编本机架构，更快
swift run PicTestRunner               # 单元测试
Scripts/check-l10n.sh --strict        # 国际化完整性检查
```

若本机 Command Line Tools 缺少 SwiftUI 宏插件（报 `External macro implementation type 'SwiftUIMacros.StateMacro' could not be found`），`make-app.sh` 会自动回退到可用的 SDK；手动 `swift build` 时自行加 `--sdk <SDK 路径>`。

## 项目结构

```
Sources/PicCore/      纯逻辑层：解码 / EXIF / 缩放数学 / 标注模型与渲染 / 调整滤镜 / 水印 / 批量 / GIF 编码（可单测）
Sources/PicBench/     应用层：SwiftUI 界面 + AppKit 视口与画布 / 截图遮罩 / 贴图 / GIF 录制 / 菜单栏
Sources/PicTestRunner/ 轻量测试执行器（CLT 环境无 XCTest）
Scripts/              打包、版本号、国际化检查、签名公证模板
.github/workflows/    CI（构建 + 测试 + 国际化检查 + universal 打包冒烟）与按 tag 发布
```

架构：SwiftUI 负责界面壳与面板，AppKit `NSView` 负责图像视口与标注画布（精确的滚轮 / 拖动事件）；采集用 ScreenCaptureKit，OCR 用 Vision。零第三方依赖。

## 更新日志

见 [CHANGELOG.md](CHANGELOG.md)。

## 反馈与贡献

- 问题反馈与功能建议请提 [Issue](https://github.com/data-joke/picbench/issues)，附上 macOS 版本与复现步骤。
- 欢迎 Pull Request；CI 会执行构建、单元测试、国际化检查和 universal 打包冒烟，全部通过才会合并。

## 许可证

[MIT](LICENSE) © 2026 data-joke
