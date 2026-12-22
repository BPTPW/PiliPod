# PiliPod Agent 开发指南

## 项目概述

- PiliPod 是一款使用 SwiftUI 开发的第三方哔哩哔哩客户端，最低支持 iOS 26.0，当前主要开发和验证平台为 iOS 27.0。
- 应用主 Target 为 `PiliPod.xcodeproj` 中的 `PiliPod`。仓库同时包含 `PiliPodTests` 单元测试和 `PiliPodUITests` UI 测试。
- Swift 代码按照职责划分目录：
    - `Models/`：API 数据模型及业务领域模型。
    - `ViewModels/`：页面状态管理及业务流程。
    - `Views/`：SwiftUI 页面。
    - `Components/`：可复用的 UI 组件。
    - `Services/`：网络请求、媒体播放、缓存及系统功能集成。
- 应用主要使用 SwiftUI，在必要时结合 UIKit 和 AVFoundation 实现相关功能。视频及直播播放使用 AVPlayer。

## 开发规范

- 在修改面向用户的功能或业务流程之前，应一并阅读相关的 ViewModel、Service、Model 和 View，充分理解现有实现。保持 API 请求、媒体播放、缓存及 UI 等职责处于各自所属的层级。
- 遵循项目现有的 SwiftUI 设计风格、本地化机制及命名规范。所有面向用户的文本均应添加至 `PiliPod/Localizable.xcstrings`，或通过项目现有的本地化辅助方法处理，不要在新增 UI 中硬编码文本。
- 优先使用 Foundation 提供的结构化 API 和项目已有的辅助方法，避免不必要地引入新的解析逻辑或网络请求抽象层。
- 保持修改范围明确，避免对无关代码、项目配置文件或自动生成文件进行不必要的修改。
- 不得提交任何凭据、Cookie、构建产物或 `xcuserdata/` 目录下的修改。
- 将哔哩哔哩 API 行为及播放地址、CDN 地址视为外部输入。在修改相关逻辑时，应保留现有的回退机制和错误处理逻辑。
- 在创建新的 UI 界面/组件时，在代码中留下可以用于样式编辑的 `#Preview` 预览。并填充静态实例数据用于测试效果。在不同状态下的预览页面可以在同一个文件中创建多个 `#Preview` 进行预览。

## 依赖管理与项目文件

- 项目使用 Swift Package Manager 管理依赖，依赖版本记录于 `PiliPod.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`，目前包含：
    - Swift Protobuf
    - ZIPFoundation
- 应通过 Xcode 或 Swift Package Manager 更新依赖，并确保 `Package.resolved` 文件同步更新。
- 除非修改内容明确涉及项目配置，否则不要手动编辑 Xcode 自动生成的项目配置内容。
- `PiliPod/Generated/` 目录包含自动生成的 Protobuf 源代码。应尽可能通过修改源定义文件或代码生成流程来完成变更，而不是直接修改生成后的代码。

## 构建与测试验证

- 本项目已配置 Xcode MCP Server（`xcode-mcp`）。在修改 Swift 代码或 Xcode 项目配置后，如需进行诊断、构建或测试验证，应优先使用其提供的相关工具。
- 进行构建或测试时，应使用 `PiliPod` Scheme，并优先选择 iOS 27 模拟器或真机作为目标平台。
- 不要默认通过 Shell 执行 `xcodebuild`。仅在当前会话无法使用 Xcode MCP 工具，或用户明确要求使用 Shell 时，才采用该方式。
- 如果需要通过 Shell 执行构建或测试，应使用 `PiliPod.xcodeproj` 项目、`PiliPod` Scheme，并明确指定 iOS 模拟器目标。
- 如果因 Xcode 版本、SDK、模拟器、依赖缓存或网络环境等原因无法完成构建或测试，应明确说明验证过程中存在的限制。

### 测试执行原则

- 默认不需要运行模拟器测试、单元测试、UI 测试或其他测试。
- 如果认为有必要通过测试验证修改的正确性或可行性，应先征求用户意见，说明测试的目的及必要性，并由用户决定是自行执行测试，还是由 Agent 执行测试。
- 未经用户同意，不要主动运行测试。
- 未实际执行的构建或测试，不得声称已经通过验证。

## 代码开始修改前的检查

在一个新的对话中，在第一次代码修改之前，请检查本地是否存在未提交的变动，如果有请先停止代码修改，告知用户还有未提交的变更，如果用户明确要求忽略，则忽略检查。

## 修改完成检查清单

在完成代码修改之前，应完成以下检查：

1. 检查代码差异（Diff），确认没有意外修改自动生成文件、`xcuserdata/` 目录或仅适用于本地环境的配置。
2. 总结本次修改涉及的文件、主要变更内容、已执行的验证及仍然存在的限制。
3. 遵循上述测试执行原则，默认不主动运行测试。如确有测试需求，应先征求用户意见。
