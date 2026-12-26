# VideoGrab 3.0.6 的组件

VideoGrab 的应用源码使用 [MIT 许可证](https://github.com/aright8-sys/VideoGrab/blob/v3.0.6/LICENSE)。应用通过独立进程调用下列工具，各组件保留自己的许可证。

- [FFmpeg 8.1.4](https://ffmpeg.org/doxygen/trunk/md_LICENSE.html) 用于合并、转码与导出。本构建使用 GPL v2 或更高版本，启用 x264、LAME 和 libass。字幕渲染使用 FriBidi、HarfBuzz 和 FreeType。Portions of this software are copyright © The FreeType Project (https://www.freetype.org/). All rights reserved.
- [yt-dlp 2026.08.19](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.08.19) 用于解析媒体和调度下载。随包提供上游的 `yt-dlp_macos`，该可执行文件按 [GPL v3 或更高版本](https://github.com/yt-dlp/yt-dlp#licensing) 分发。其依赖的许可证和源码地址见 [THIRD_PARTY_LICENSES.txt](https://github.com/yt-dlp/yt-dlp/blob/2026.08.19/THIRD_PARTY_LICENSES.txt)。在应用中更新内核后，实际版本可能更高。
- [vg-engine](https://github.com/aright8-sys/VideoGrab/tree/v3.0.6/engine) 负责直链分段和 BT 下载，使用 [anacrolix/torrent](https://github.com/anacrolix/torrent)。应用内附 Go 模块清单及依赖许可。
- [Deno](https://github.com/denoland/deno) 按需安装。

## 源码和构建

[MediaSources.tar.gz](https://github.com/aright8-sys/VideoGrab/releases/download/v3.0.6/MediaSources.tar.gz) 包含本次 FFmpeg 构建所用源码包、构建脚本、校验清单和 yt-dlp 上游源码包。FFmpeg 及其外部库均使用未修改的上游源码。在 [v3.0.6 源码目录](https://github.com/aright8-sys/VideoGrab/tree/v3.0.6) 运行 `./scripts/build-media.sh` 即可重建 FFmpeg。也可以先将压缩包中 sources 目录里的源码压缩文件复制到 `.build/oss/src/`，脚本会校验并复用它们。

在访达中右键 VideoGrab，选择「显示包内容」，进入 `Contents/Resources/Licenses` 可查阅许可文本。请只下载有权保存的内容。
