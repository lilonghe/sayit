<p align="center">
  <img src="Assets/AppIcon.png" width="112" alt="SayIt app icon">
</p>

<h1 align="center">SayIt</h1>

<p align="center">在 macOS 上选中中文，顺手学会自然的英文表达。</p>

<p align="center">
  <img alt="Version" src="https://img.shields.io/badge/version-0.0.1-blue">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-15%2B-black">
  <img alt="Architecture" src="https://img.shields.io/badge/arch-arm64-lightgrey">
</p>

SayIt 是一个轻量的 macOS 菜单栏划词翻译工具。选中中文后点击选区附近的小图标，即可并行查看多个翻译结果。每个渠道可以独立开启，也可以随时关闭。

## 功能

- **忠实翻译**：接入中国大陆可直接访问的有道智云文本翻译。
- **Apple 翻译**：使用 macOS 本地中英翻译语言包，无 API Key，原文不经过第三方服务。
- **自然表达**：支持 Magpie 等 OpenAI Chat Completions 兼容接口，输出自然英文译文。
- **独立渠道**：三路可任意组合，结果独立加载、报错和复制。
- **紧凑浮层**：白底无边框单行结果，长句横向滚动，避免打断当前工作。
- **系统服务**：支持从兼容应用的右键「服务 → 用 SayIt 翻译」调用。
- **本地凭证**：API 密钥仅存入 macOS 钥匙串，本次运行首次需要时后台读取并缓存。
- **隐私边界**：不读取剪贴板、不保存翻译历史、不模拟复制选中文字、不使用 OCR。

## 下载

从仓库的 Releases 页面下载最新版本：

[前往 GitHub Releases](https://github.com/lilonghe/sayit/releases)

**SayIt 0.0.1**

- 系统要求：macOS 15 或更高版本
- 当前发布包架构：Apple Silicon `arm64`
- 发布包：`SayIt-0.0.1-macos-arm64.zip`

解压后将 `SayIt.app` 移入「应用程序」，首次启动时按提示授予辅助功能权限。

> 0.0.1 使用 Apple Development 证书签名，尚未经过 Apple 公证。首次打开时如果系统提示无法验证开发者，请在 Finder 中右键应用并选择「打开」。

## 使用

1. 启动 SayIt，点击菜单栏中的对话气泡图标，进入「设置与试译」。
2. 开启需要的翻译渠道。
3. 有道智云：填写应用 ID 和应用密钥，并在[有道智云](https://ai.youdao.com/)开通文本翻译服务。
4. Apple 翻译：未安装中英语言包时，点击「前往系统设置」，进入「通用 → 语言与地区 → 翻译语言」下载。
5. 大模型：填写接口地址、模型名称和 API Key，点击一次「保存并试译」。
6. 点击「前往授权」，在「系统设置 → 隐私与安全性 → 辅助功能」中开启 SayIt。
7. 在其他应用选中中文，点击选区附近的 SayIt 图标查看译文。

普通配置和渠道开关会立即保存。API 密钥只有在点击「保存并试译」时写入钥匙串。

## 大模型接口

SayIt 使用非流式 OpenAI Chat Completions 协议：

| 填写内容 | 实际请求路径 |
| --- | --- |
| `https://example.com` | `/v1/chat/completions` |
| `https://example.com/v1` | `/v1/chat/completions` |
| `https://example.com/api/v1` | `/api/v1/chat/completions` |
| `https://example.com/v1/chat/completions` | 保持该路径 |

支持明确填写 `http://` 或 `https://`。本地服务可以使用 `http://localhost:8080/v1`；公网服务建议使用 HTTPS。地址中不能包含用户名、密码、查询参数或片段，API Key 应填写在单独输入框。

## 使用边界

- 仅支持能够通过辅助功能 API 提供选中文字和位置的应用。图片、部分 PDF、终端和自绘控件可能无法划词。
- 每次最多翻译 5000 个字符，每个网络请求超时 30 秒。
- 原文会发送到用户开启的翻译服务，并受对应服务商计费和配额规则约束。
- Apple 翻译需要系统中已安装简体中文和英文翻译语言包。朗读语音包与翻译语言包不是同一资源。
- 部分应用不提供 macOS 文本服务，因此右键「服务」入口可能不可用。

## 开发

项目使用 Swift Package Manager，无第三方运行时依赖。

```sh
swift test
./scripts/build-app.sh
open dist/SayIt.app
```

构建脚本要求本机存在有效的 Apple Development 证书，并拒绝 ad-hoc 签名。多张证书环境下通过 `SIGNING_IDENTITY` 指定证书名称或 SHA-1：

```sh
SIGNING_IDENTITY="Apple Development: Your Name (XXXXXXXXXX)" ./scripts/build-app.sh
```

应用图标由 AppKit 绘制，可重新生成：

```sh
swift scripts/generate-icons.swift
```

## 当前验证状态

- 17 项 Swift 单元测试覆盖渠道配置、接口地址、请求格式、响应解析、有道签名、选区坐标、密钥草稿和单行展示。
- Release 构建与严格签名校验通过。
- 已在 TextEdit 验证划词图标、结果浮层和本地大模型翻译。
- 有道真实凭证请求及其他应用的辅助功能兼容性仍建议在使用中继续验证。
