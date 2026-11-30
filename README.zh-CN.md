---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 5d07d2a0972a0d09c393d9e3d9083ecd_2babd2eeec9b11f1a20652540072b1e8
    ReservedCode1: WPYoqYYs+ZCZLguZcUiffRBGF3sdoouohKGpC0H07GIduQUbb2lIC4Dhg5HGnjsIwsI1kkOCy7HOeXl5TSjqvw6BHSy6a1RO0oJ0i81y/ufunlABJSMxAWyugKV/Jw10+h2USQGz9x1kH2chSipH2qRtIfKaRoAlUUJmsTi8zEXP8KYc1MvsU/rDksE=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 5d07d2a0972a0d09c393d9e3d9083ecd_2babd2eeec9b11f1a20652540072b1e8
    ReservedCode2: WPYoqYYs+ZCZLguZcUiffRBGF3sdoouohKGpC0H07GIduQUbb2lIC4Dhg5HGnjsIwsI1kkOCy7HOeXl5TSjqvw6BHSy6a1RO0oJ0i81y/ufunlABJSMxAWyugKV/Jw10+h2USQGz9x1kH2chSipH2qRtIfKaRoAlUUJmsTi8zEXP8KYc1MvsU/rDksE=
---

# iMporter

[English](README.md) | **简体中文**

一款原生 macOS 应用，用于浏览、筛选并导入通过 USB 连接的 iPhone 上的照片与视频，
目标很具体：补上 Apple「图像捕捉」在日常使用中不够用的那一段流程。

「图像捕捉」给的是一面平铺缩略图和「全部导入」。iMporter 关心的是导入之前那一步：
先看清楚手机里到底有什么，把不要的挑出来，再决定拷什么。

> ## ⚠️ 使用前必读：iMporter 做不到的四件事
>
> iMporter 完全构建在 `ImageCaptureCore` 之上。通过 USB/PTP 连接时，这个框架并不
> 暴露以下信息，因此以下均为**框架层面的限制，不是提个 PR 就能修好的 bug**：
>
> 1. **在 iPhone 上删除文件不生效。** 删除调用会返回成功，资产仍留在设备上，重连后
>    重新出现。iMporter 因此改为回读文件校验，绝不在文件仍在时报告删除成功——真要删除，
>    请用「图像捕捉」或直接在手机上操作。
> 2. **读不到设备的媒体类型。** 能拿到的只有文件后缀 / 粗略 UTI（JPEG、HEIC、MOV、
>    MP4）。截屏、自拍、全景、连拍、慢动作、延时摄影这些分类都不对外暴露，所以按媒体
>    类型筛选**只能靠后缀判断**。
> 3. **读不到用户在 iPhone 上自建的相册。** `ICCameraDevice.mediaFiles` 是扁平列表，
>    `ICCameraFolder` 只对应 DCIM 目录树。「照片」库里的相册（包括你自己建的）无法枚举。
> 4. **拿不到实况照片的动态部分。** `ICCameraFile` 只暴露 `sidecarFiles` 与
>    `pairedRawImage`，没有配对视频属性，实况照片只能作为静态图导入。
>
> 以上四条均已在真机复现，环境与细节见下方「已知限制」。

## 下载

到 [Releases](https://github.com/tychoon/iMporter/releases) 下载 DMG，把 `iMporter.app`
拖进「应用程序」文件夹即可运行。

当前构建**仅支持 Apple Silicon（arm64）**，且为 ad-hoc 签名、未经过公证，首次打开需要
多做一步：右键点应用 → **打开**，或在终端清除隔离属性：

```bash
xattr -dr com.apple.quarantine /Applications/iMporter.app
```

## 功能

- 自动连接设备，缩略图以瀑布流形式加载
- 按媒体类型（照片 / 视频）、日期范围、设备筛选
- 单击预览，双击或空格进入全屏查看，内置 AVKit 视频播放
- 支持 ⌘ 点选与拖拽框选多选
- 批量导入，逐文件进度；导入台账记录已导出的文件，下次自动跳过
- 删除请求不信任回调结果，改为回读设备字节校验，绝不在文件仍在时报告成功

## 环境要求

- macOS 14 或更高，且为 Apple Silicon（arm64，未提供 Intel 版本）
- Xcode 15+ 或 Swift 5.9 工具链
- iPhone / iPad 通过 USB 连接，已解锁并信任本机

## 构建

```bash
git clone <repo-url> iMporter
cd iMporter
swift build -c release
# 或用 Xcode 打开 Package.swift
```

`Resources/Info.plist` 为打包元数据。要生成独立的 `.app`，把编译产物包进 app bundle，
并将 `assets/iMporter-AppIcon.icns` 复制到 `Contents/Resources/`。

## 已知限制

### 1. 设备端删除不生效

通过 `ImageCaptureCore` 发出的删除请求要么被静默丢弃，要么只删掉了 DCIM 目录项而没有
同步 `Photos.sqlite`，于是重连后资产又「复活」。Apple 自家的「图像捕捉」表现完全一致，
说明问题位于 iOS 侧的 PTP 会话，而非客户端代码。iMporter 不采信完成回调，而是回读设备
上的文件确认；设备拒绝时提示并可引导打开「图像捕捉」。

### 2. 媒体类型只能靠文件后缀判断

框架只提供粗粒度的 UTI。截屏 / 自拍 / 全景 / 连拍 / 慢动作 / 延时摄影等分类都拿不到，
因此 iMporter 里按「媒体类型」分组与筛选是基于后缀推断的，结果是近似的（例如一张 HEIC
截屏和一张 HEIC 照片在这一层无法区分）。

### 3. 只有 DCIM 目录，没有相册结构

`ICCameraDevice.mediaFiles` 返回的是扁平文件列表，`ICCameraFolder` 能遍历 DCIM 层级，
但到此为止。「照片」库里定义的相册——你自建的相册、智能相册、共享相册——都不在 USB
会话能看到的范围内。

### 4. 实况照片没有配对视频

`ICCameraFile` 有 `sidecarFiles` 与 `pairedRawImage`，却没有 Photos 框架里 `pairedVideo`
那样的对应属性。动态部分通常不通过这条路径传输，实况照片到了 Mac 上就只剩一张静态图。

以上问题均在 macOS 27.2.1（26B131）+ iPhone 12 Pro Max 上复现，并已通过反馈助理提交
给 Apple。

## 隐私

iMporter 仅通过 ImageCaptureCore 与设备通信。不发起任何网络请求，不采集统计信息，除你
指定的目标文件夹与用于去重的小型导入台账外不写入任何位置。

## 状态

个人项目，迭代中开发。欢迎提 Issue 与 PR，但接口和界面仍会变动。

## 许可证

MIT，见 [LICENSE](LICENSE)。
*（内容由AI生成，仅供参考）*
