# 飞咕 Feigu 的作者与来源

**项目作者和维护者**　智医AI · 唐亚貌　[tangyamao@gmail.com](mailto:tangyamao@gmail.com)<br>
**发布仓库**　[github.com/tangyamao-zhiyi/Feigu](https://github.com/tangyamao-zhiyi/Feigu)

飞咕是独立的 macOS 遥控器应用。项目的原创代码、文档和按键说明图使用 [MIT 许可](LICENSE)。下列上游代码保留各自的版权声明与许可。复制或分发时请一并保留。

## 蓝牙语音协议与解码

[Sources/ATVV](Sources/ATVV) 中的协议、错误类型与 IMA/DVI ADPCM 解码器基于 [vRemoter v1.2.3](https://github.com/VincentKingHsu/vRemoter/tree/19432375b8ead55f7614fd5bb848d8b7460dee44) 中的 ATVV 实现。飞咕调整了解码步长表。该上游项目沿用了 mi-ao 的部分代码，并列出 ATVVoice 和 Google Voice over BLE 规范作为参考。

| 项目 | 原版权声明 | 许可原文 |
| --- | --- | --- |
| [vRemoter](https://github.com/VincentKingHsu/vRemoter) | Copyright (c) 2026 Sima Qingfeng | [MIT](Licenses/vRemoter-LICENSE) |
| [mi-ao](https://github.com/fanxeon/mi-ao) | Copyright (c) 2026 FanXeon@Poemcoder with Codex | [MIT](Licenses/mi-ao-LICENSE) |
| [ATVVoice](https://github.com/b0o/ATVVoice) | Copyright (c) 2026 Maddison Cohodas | [MIT](Licenses/ATVVoice-LICENSE) |

协议参考 [Google Voice over BLE v1.0](https://wangefan.github.io/linux_kernel_driver/resources/Google_Voice_over_BLE_spec_v1.0.pdf)。飞咕的 [FeiguMic](Driver/FeiguMic.cpp) 是独立实现的 Core Audio 输入插件。发行包不包含 vRemoteDriver 或 BlackHole。

## 图标与品牌

「智医AI」「飞咕 Feigu」的品牌标识、机器人形象、[应用图标](Resources/AppIcon.icns)和[图标原图](Resources/FlyingMascot.png)由智医AI · 唐亚貌保留权利，不在 MIT 授权范围内。[项目横幅](docs/feigu.png)、[按键指南](docs/feigu-guide.svg)及界面截图中的智医AI 标志和角色形象同样保留权利。可以按原样构建并使用本项目，若另行发布衍生产品，请替换为自己的名称与图标，或联系作者取得许可。

文中提及的第三方产品名称和遥控器按键标记仅用于说明兼容性和操作方式。飞咕与这些产品的厂商没有官方隶属关系。
