# iMporter

一款原生 macOS 应用，用于浏览、筛选并导入通过 USB 连接的 iPhone 上的照片与视频。
目标很具体：补上 Apple「图像捕捉」在日常使用中不够用的那段流程。

「图像捕捉」给的是一面平铺缩略图和「全部导入」。iMporter 关心的是导入之前那一步：
先看清楚手机里有什么，把不要的挑出来，再决定拷什么。

## 功能

- 自动连接设备，缩略图以瀑布流形式加载
- 按媒体类型（照片 / 视频）、日期范围、设备筛选
- 单击预览，双击或空格进入全屏查看，内置 AVKit 视频播放
- 支持 ⌘ 点选与拖拽框选多选
- 批量导入，逐文件进度；导入台账记录已导出的文件，下次自动跳过
- 删除请求不信任回调结果，改为回读设备字节校验，绝不在文件仍在时报告成功
  （见下方已知限制）

## 环境要求

- macOS 14 或更高
- Xcode 15+ 或 Swift 5.9 工具链
- iPhone / iPad 通过 USB 连接，已解锁并信任本机

## 构建

```bash
git clone <repo-url> iMporter
cd iMporter
swift build -c release
# 或用 Xcode 打开 Package.swift
```

`Resources/Info.plist` 为打包元数据。要生成独立的 `.app`，把编译产物包进 app
bundle，并将 `assets/iMporter-AppIcon.icns` 复制到 `Contents/Resources/`。

## 已知限制

以下问题均在 macOS 27.2.1（26B131）+ iPhone 12 Pro Max 上复现，**不是本应用的
缺陷**，而是 ImageCaptureCore 通过 USB/PTP 能拿到的信息本身就有限。相关反馈已提交
给 Apple。

| 方面 | 实际表现 |
| --- | --- |
| 设备端删除 | 通过 ImageCaptureCore 删除会返回成功，但资产并未从 iPhone 移除，重连后重新出现。「图像捕捉」表现完全一致，问题位于 iOS 侧的 PTP 会话。iMporter 会回读文件校验，设备拒绝时提示并引导打开「图像捕捉」。 |
| 相册 | `ICCameraDevice.mediaFiles` 是扁平列表，`ICCameraFolder` 仅对应 DCIM 目录结构。「照片」库中的相册（含用户自建相册）无法枚举。 |
| 实况照片 | `ICCameraFile` 只暴露 `sidecarFiles` 与 `pairedRawImage`，没有配对视频属性。动态部分通常不对外暴露，因此实况照片只能作为静态图导入。 |
| 媒体类型 | 无法取得截屏 / 自拍 / 全景 / 连拍 / 慢动作 / 延时摄影等分类，框架只提供 JPEG、HEIC、MPEG-4 这类粗略 UTI。 |

## 隐私

iMporter 仅通过 ImageCaptureCore 与设备通信。不发起任何网络请求，不采集统计信息，
除你指定的目标文件夹与用于去重的导入台账外不写入任何位置。

## 状态

个人项目，迭代中开发。欢迎提 Issue 与 PR，但接口和界面仍会变动。

## 许可证

MIT，见 [LICENSE](LICENSE)。
