<p align="center"><img src="Resources/FlyingMascot.png" width="112" alt="智医AI 飞咕"></p>
<h1 align="center">飞咕 Feigu</h1>
<p align="center"><strong>把 Chromecast 语音遥控器变成 Mac 的听写键、录音笔和翻页器。</strong></p>
<p align="center">智医AI · 唐亚貌　<a href="mailto:tangyamao@gmail.com">tangyamao@gmail.com</a></p>
<p align="center"><a href="https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.57">下载 v0.3.57</a>　·　<a href="docs/feigu-guide.png">高清按键图</a>　·　<a href="docs/usage.md">使用说明</a>　·　<a href="#从源码构建">从源码构建</a>　·　<a href="NOTICE.md">项目来源</a></p>

在聊天框里打好「周五开会」，把光标放到「周五」后面，按住黑键说「下午三点」。松开后，你会看到「周五下午三点开会」。时间说错了，60 秒内轻按独立的返回键就能撤掉刚才那一段。确认无误后，把光标移到末尾，短按白色中键发送。

![飞咕主窗口，左侧为遥控器按键图解，右侧为设备、日常模式、录音和诊断](docs/window.png)

*上图采用模拟设备状态。[查看拉大窗口后的效果](docs/window-wide.png)*

## 可以用它做什么

- **说一句，改一句。** 在 ChatGPT、Codex 和豆包里，用黑键把听写插入当前光标处。手打和听写可以混用。ChatGPT 网页和 Codex 桌面版回复时，只要输入框可编辑，就能先准备下一句，等回复结束再自己发送。
- **边讲边翻页。** 在 PowerPoint 放映或 Codex 全屏演示中，轻按圆环左右沿前进或后退，短按返回键退出放映。回到聊天框，左右沿就能逐字移动光标。
- **把灵感留成原声。** 长按白色中键 2 秒开始连续录音，长按静音键 2 秒保存 WAV。在飞咕里试听，或点「复制」后直接粘贴到访达、剪辑软件等支持文件粘贴的地方。
- **用原声和 Skydive 对话。** 短按 Netflix 进入语音模式。按住黑键，等「Skydive 正在听」再说话，松手停止传声。等回答结束，下一句直接再按住黑键。
- **拿起遥控器就能查按键。** 左侧图解每 4 秒切换一次，按实体键会高亮对应位置。拖动窗口右下角，图解、按键和说明文字随可用空间放大。

## 下载前先看

| 项目 | 要求 |
| --- | --- |
| 硬件 | Apple 芯片 Mac 和 Chromecast Voice Remote。已验证 A0、固件 26.2、HID 0x0110。其他固件、同外形遥控器的按键支持情况可能不同。 |
| 收音、录音和试听 | macOS 13 或更新版本。 |
| 日常模式和中文听写 | macOS 26 或更新版本。听写需要系统已安装中文语音模型。 |
| 实时语音 | Skydive 和 FeiguMic 输入插件。普通文字听写、录音和演示控制可独立使用。 |

> [!IMPORTANT]
> [完整安装包 · Apple Silicon](https://github.com/tangyamao-zhiyi/Feigu/releases/download/v0.3.57/Feigu-0.3.57-macOS-arm64.pkg) 是开发构建，**没有 Developer ID 安装包签名，未经 Apple 公证**。完整安装包含飞咕和系统级音频插件，需管理员确认。请先核对[发布说明和 SHA-256](https://github.com/tangyamao-zhiyi/Feigu/releases/tag/v0.3.57)。若系统拦截，请停止安装，不要关闭系统安全保护。只想使用听写或翻页，可以自行构建主程序。

## 第一次使用

1. 在 Mac 的「系统设置 → 蓝牙」里配对遥控器。安装后，从「应用程序」打开「飞咕」。
2. 对照飞咕的「连接与授权」，核对型号，允许蓝牙并连接。要使用日常模式，请在「隐私与安全性 → 辅助功能」中允许飞咕，返回后点「重新检测」。
3. 选择可写的录音保存目录，确认显示「设备和权限已就绪」和「听写已开启 · 白键确认发送」。
4. 打开空白聊天输入框，按住黑键说一句，松开检查文字。第一次试用可以只练习插入和撤销，无需提交。

## 一张图看懂遥控器

[打开高清 PNG](docs/feigu-guide.png)　·　[可缩放 SVG](docs/feigu-guide.svg)　·　[逐键文字说明与故障排查](docs/usage.md)

![飞咕日常模式十组按键及 Skydive 连续对话说明](docs/feigu-guide.png)

> [!WARNING]
> **白色中键短按一次就可能发送手写或改过的正文。** 短按黑键也可确认 60 秒内未修改的纯听写草稿。Codex 和 Skydive 收到指令后可能执行任务。右下角信号源键按满 1 秒松开会请求退出整个前台应用，浏览器所有窗口都会受影响。电源键按满 3 秒松开会发起解除配对，最终由你在 Mac 上确认。

## 声音、文字与权限

- 普通听写使用 macOS 本机中文语音模型。飞咕通过辅助功能检查前台应用、输入框、草稿和光标，以便编辑和确认。文字进入目标应用后，由该应用处理。请勿在含敏感信息的对话中试用。
- 录音保存在你选择的目录。「复制」写入 WAV 文件引用，粘贴前请保留原文件。诊断日志由你手动导出，提交问题前请先检查内容。
- Skydive 模式会临时把系统默认输入切换到飞咕麦克风，其他应用可能跟随。出现「系统代收」时，先确认只有 Skydive 用麦，没有其他录音、会议或共享。退出时飞咕会尝试恢复原输入。[插件安装、两句测试与卸载](Driver/安装与恢复.md)

## 从源码构建

在 Apple 芯片 Mac 上准备支持 macOS 26 Speech API 的 SDK、Swift 编译器、Clang 和 Python 3。以下命令在项目根目录运行。

```bash
git clone https://github.com/tangyamao-zhiyi/Feigu.git
cd Feigu
bash build.sh
```

主程序位于 `Build/0.3.57/飞咕.app`。只构建主程序不会安装音频插件。按需运行以下命令。

```bash
bash test.sh       # 离线检查，使用模拟窗口和合成音频
bash package.sh    # 生成并检查含 FeiguMic 的安装包，输出到 output/
```

打包脚本默认生成本机开发包，不会自动安装或公证。v0.3.57 在开发机上通过 1090 项离线检查和 4 项安装包检查。实体遥控器、实际对话框和放映窗口仍受固件、应用版本及界面变化影响。

## 贡献与来源

欢迎在 [Issues](https://github.com/tangyamao-zhiyi/Feigu/issues) 提供 macOS 版本、飞咕版本、遥控器型号、前台应用、操作步骤和提示原文。请遮住聊天正文、个人账号、设备标识和本机路径，无需上传录音。

由 **智医AI · 唐亚貌** 开发维护，联系 [tangyamao@gmail.com](mailto:tangyamao@gmail.com)。感谢 [vRemoter](https://github.com/VincentKingHsu/vRemoter)、[mi-ao](https://github.com/fanxeon/mi-ao) 和 [ATVVoice](https://github.com/b0o/ATVVoice) 的开源工作。

代码与文档采用 [MIT 许可](LICENSE)。智医AI 图标、角色与品牌标识保留权利。上游代码的来源、改动和各项许可见 [NOTICE.md](NOTICE.md)。
