![智医AI · 飞咕 Feigu，用遥控器和 Mac 说话](docs/feigu.png)

<p align="center"><a href="https://tangyamao-zhiyi.github.io/Feigu/">飞咕官网</a>　·　<a href="README.en.md">English guide</a>　·　<a href="https://tangyamao-zhiyi.github.io/Feigu/en/">English website</a></p>

<h1 align="center">飞咕 Feigu｜谷歌遥控器 Mac 语音输入工具</h1>
<p align="center">Google Chromecast Voice Remote for macOS　·　实测型号 <strong>G9N9N</strong></p>

<p align="center">
  <a href="https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.83"><strong>下载 v0.3.83</strong></a>　　·　　<a href="docs/feigu-guide.png">高清按键图</a>　　·　　<a href="docs/usage.md">使用说明</a>　　·　　<a href="#从源码构建">从源码构建</a>
</p>

用谷歌 Chromecast 蓝牙遥控器在 Mac 上进行语音输入、选窗、截图、鼠标移动、录音和 PPT 翻页。按住黑键说话，松开后文字就插在光标处。说错了，轻按返回键撤销这一段。确认无误后，短按白色中键发送。

| 想做什么 | 怎么按 |
| --- | --- |
| 在当前桌面换窗口 | 短按 Home，圆环四向选窗，核对蓝色对勾或窗口名，白键打开。 |
| 复制截图 | 快速双击 Home，复制指针所在的整块屏幕。用 ⌘V 粘贴，飞咕不会自动发送。 |
| 在任意应用移动鼠标 | 按住 Home 1.2 秒松手。圆环轻按微调，长按加速，松手即停。再次长按 Home 退出。 |
| 调音量或缩放 | 静音键轻按切换静音。侧键轻按调音量，按住 0.6 秒再松手缩放。 |
| 临时切换应用 | 短按信号源回上一应用，长按 1 秒松开隐藏，再短按恢复。 |
| 在 ChatGPT、Codex、豆包里写消息 | 圆环左右移动光标，按住黑键补一句。手打和听写可以混用。 |
| 录下原声 | 长按白键 2 秒开始，长按静音键 2 秒保存 WAV。可直接试听、复制文件。 |
| 控制 PowerPoint 或 Codex 全屏放映 | 退出鼠标模式后圆环左右翻页，短按返回结束。长按 YouTube 1.2 秒返回 PPT。 |
| 和 Skydive 连续对话 | 短按 Netflix，按住黑键，等「正在听」再说。松手等回复，下一句再按住。 |

## 遥控器怎么选

飞咕实测 **Google Chromecast Voice Remote（G9N9N）**。淘宝搜 `谷歌 G9N9N 蓝牙语音遥控器`，下单前请卖家确认机身型号和蓝牙收音功能。只需遥控器，无需电视棒。

[在淘宝搜索 G9N9N](https://s.taobao.com/search?q=%E8%B0%B7%E6%AD%8C%20G9N9N%20%E8%93%9D%E7%89%99%E8%AF%AD%E9%9F%B3%E9%81%A5%E6%8E%A7%E5%99%A8)　·　[更多搜索词、卖家询问模板和到手测试](docs/g9n9n.md)

## 开始使用

窗口顶部可切换 **中文 / English**，会记住你的选择。切换界面语言后，听写仍使用本机中文模型。

需要 **Apple 芯片 Mac**。收音和录音需要 macOS 13 或更新版本，日常模式和中文听写需要 macOS 26 或更新版本及本机中文语音模型。

> [!IMPORTANT]
> [完整安装包](https://github.com/tangyamao-zhiyi/Feigu/releases/download/v0.3.83/Feigu-0.3.83-macOS-arm64.pkg) 为开发构建，**没有 Developer ID 安装包签名，未经 Apple 公证**。包含系统级音频插件，需管理员确认。请先核对[下载页的 SHA-256](https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.83)。若系统拦截，请停止安装，保留安全保护。

1. 在「系统设置 → 蓝牙」中配对遥控器，从「应用程序」打开飞咕。
2. 按窗口提示核对型号、允许蓝牙和辅助功能，选择录音目录。
3. 看到「设备和权限已就绪」后，点进空白聊天框，先试试听写和撤销。

更新后从「应用程序」打开「飞咕」，按窗口标题确认版本。Mac 可能要求重新允许蓝牙和辅助功能。首次双击 Home 时，按系统提示授予屏幕录制权限。

![飞咕主窗口，模拟连接状态下的动态按键图解和日常模式](docs/window.png)

[查看鼠标模式示意](docs/window-wide.png)　·　[安装或卸载 Skydive 麦克风插件](Driver/安装与恢复.md)

## 按键速查

[互动遥控器](https://tangyamao-zhiyi.github.io/Feigu/#keys)　·　[高清 PNG](docs/feigu-guide.png)　·　[矢量 SVG](docs/feigu-guide.svg)　·　[完整说明与常见问题](docs/usage.md)

![飞咕 0.3.83 的 11 组按键和 Home 三种按法](docs/feigu-guide.png)

**发送前请确认对话和正文。** 鼠标模式下，若焦点仍在聊天输入框里，白键也可能发送。 短按白键可发送手打或修改过的内容，短按黑键可发送 60 秒内未改的纯听写草稿。Codex 和 Skydive 收到指令后可能执行任务。

<details>
<summary><strong>声音、文字与权限</strong></summary>

- 中文听写在本机处理。飞咕用辅助功能核对前台应用、输入框、草稿和光标。文字进入目标应用后由该应用处理。
- 双击 Home 只截取鼠标所在的显示器，将 PNG 写入系统剪贴板。请在粘贴前核对整屏内容。
- 录音保存在你选择的目录。「复制」写入 WAV 文件引用，粘贴前请保留原文件。
- Skydive 实时模式需要 FeiguMic 插件，会临时切换系统默认输入。其他应用也可能收到音频。出现系统代收提示时，先确认只有 Skydive 用麦，且没有其他录屏、共享或通话。退出时飞咕会尝试恢复原输入。

</details>

## 从源码构建

准备支持 macOS 26 Speech API 的 SDK、Swift、Clang 和 Python 3。在 Apple 芯片 Mac 上运行以下命令。

```bash
git clone https://github.com/tangyamao-zhiyi/Feigu.git
cd Feigu
bash build.sh
```

主程序位于 `Build/0.3.83/飞咕.app`。普通听写、录音和翻页可独立使用。开发时按需运行以下命令。

```bash
bash test.sh       # 离线检查，使用模拟窗口和合成音频
bash package.sh    # 将主程序和可选的实时语音插件打包到 output/
```

离线测试覆盖按键时序、模拟选窗、聊天输入、放映、截图复制、双语界面和音频设备。打包时还会检查安装路径、载荷及插件接口。打包脚本不会自动安装或公证。

---

**智医AI · 唐亚貌**　[tangyamao@gmail.com](mailto:tangyamao@gmail.com)　·　[反馈问题](https://github.com/tangyamao-zhiyi/Feigu/issues)

感谢 vRemoter、mi-ao 和 ATVVoice。代码与文档采用 [MIT 许可](LICENSE)，图标、角色和品牌标识保留权利。详见[来源与署名](NOTICE.md)。
