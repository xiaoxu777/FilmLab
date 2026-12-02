<div align="center">

<img src="docs/readme/icon.png" width="128" alt="FilmLab 图标">

# FilmLab

**Mac 上的胶片暗房。**<br>
打开 RAW，选一种胶片，冲出一张照片。

[![最新版本](https://img.shields.io/github/v/release/xiaoxu777/FilmLab?display_name=release&label=latest&color=e8a040)](https://github.com/xiaoxu777/FilmLab/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555)
![Apple 芯片](https://img.shields.io/badge/Apple%20silicon-only-555)
[![许可：GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-555)](license/LICENSE)

[English](README.md) · **简体中文**

<br>

<a href="https://github.com/xiaoxu777/FilmLab/releases/latest"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD-macOS%20%E7%89%88-e8a040?style=for-the-badge&logo=apple&logoColor=white" height="44" alt="下载 macOS 版 FilmLab"></a>

<br><br>

<img src="docs/readme/hero.jpg" width="100%" alt="FilmLab：CineStill 800T 片边和日期后背">

</div>

## 四步

<p align="center">
<img src="docs/readme/steps.webp" width="100%" alt="导入、挑胶片、加胶片样子、导出">
</p>

1. **导入照片**：插上存储卡，或者拖进文件夹。
2. **挑一种胶片**：按住空格看原片。
3. **加上胶片样子**：片边、日期后背、签名。
4. **选好发去哪里**：尺寸自动配好。

## 一张照片，三种胶片

<table>
<tr>
<td width="33%"><img src="docs/readme/film-portra-400vc.jpg" alt="Portra 400VC"></td>
<td width="33%"><img src="docs/readme/film-velvia-50.jpg" alt="Velvia 50"></td>
<td width="33%"><img src="docs/readme/film-delta-400.jpg" alt="Delta 400"></td>
</tr>
<tr>
<td align="center">Portra 400VC</td>
<td align="center">Velvia 50</td>
<td align="center">Delta 400</td>
</tr>
</table>

不是 LUT。光线先穿过胶片的染料层，再穿过相纸的，带颗粒和光晕，全尺寸约一秒出图。

## 细看

<table>
<tr>
<td width="50%"><img src="docs/readme/develop.jpg" alt="冲洗：胶片和相纸"></td>
<td width="50%"><img src="docs/readme/black-and-white.jpg" alt="黑白胶片"></td>
</tr>
<tr>
<td align="center"><b>冲洗</b><br>选胶片，选相纸</td>
<td align="center"><b>黑白</b><br>Ilford、Kodak 等</td>
</tr>
<tr>
<td width="50%"><img src="docs/readme/export.jpg" alt="按平台导出"></td>
<td width="50%"><img src="docs/readme/phone-preview.jpg" alt="手机样子预览"></td>
</tr>
<tr>
<td align="center"><b>导出</b><br>朋友圈、Instagram、微博、小红书…</td>
<td align="center"><b>手机预览</b><br>发之前先看看</td>
</tr>
</table>

- **五个模式：** 图库 · 冲洗 · 二级调色 · 个性化 · 导出。
- **普通 | 专业：** 只留常用选择，或者给出全部控件。
- **片边：** 135、半格、XPan、Super 8、645 到 6×17。
- **水印：** 文字、手写、PNG，或者你的签名。
- **照片只留在你的 Mac 上。**
- **简体中文、繁體中文、日本語、English。**

<details>
<summary><b>一图看懂</b></summary>
<br>
<img src="docs/readme/guide-zh.jpg" width="100%" alt="FilmLab 使用长图">
</details>

## 下载

在 **[Releases](https://github.com/xiaoxu777/FilmLab/releases/latest)** 下载最新的 `.dmg`。
需要 Apple 芯片、macOS 14 或更新。装好之后 FilmLab 会自己更新。

## 编译

需要 Xcode 27 或更新并装好 Metal 工具链（`xcodebuild -downloadComponent MetalToolchain`）。

```bash
# 引擎和资源：第一次，以及 engine/ 有改动之后
app/SpektraLab/tools/build_engine_mac.sh
cd app/SpektraLab
# 按源码生成 Xcode 工程
python3 gen_project.py
# 编译 Release 版
zsh tools/filmlab_build.sh
# 装到 /Applications（会关掉正在运行的 FilmLab）
zsh tools/install_filmlab.sh
# 可选：打包 DMG
zsh tools/filmlab_dmg.sh
```

## 致谢

FilmLab 建立在两个项目之上，感谢它们：

- **[SpektraLab](https://github.com/JamesQiu2005/SpektraLab)**，作者 JamesQiu2005（Hanze Qiu），
  GPL-3.0-or-later。FilmLab 从 SpektraLab 修改而来；引擎、目录和 App 的很多部分是 SpektraLab 的成果。
- **[spektrafilm](https://github.com/andreavolpato/spektrafilm)**，作者 Andrea Volpato，GPL-3.0-or-later。
  胶片模拟、实测的胶片和相纸数据、冲印和扫描模型来自 spektrafilm；这些数据和由它烘焙的 LUT 采用 CC BY-SA 4.0。

FilmLab 与这两个项目没有隶属关系，也未获它们背书。

## 许可

GPL-3.0-or-later（`license/LICENSE`）。spektrafilm 的数据、LUT 及其直接衍生物为 CC BY-SA 4.0
（`license/SPEKTRAFILM_LICENSE.txt`）。FilmLab 来自哪里、改了什么，见 `license/NOTICE.md`；
其他组件（metal-cpp、spklib、LibRaw）及其许可也列在那里。
