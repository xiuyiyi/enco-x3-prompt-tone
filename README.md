# Enco X3 Prompt Tone Toolkit (Unofficial)

> 本项目为独立非官方工具，与 OPPO、一加（OnePlus）、欢太（HeyTap）及其关联公司没有任何隶属、赞助或认可关系。所有品牌名称与型号仅用于说明兼容设备。
> 本项目仅用于个人已拥有设备的互操作性研究与学习，不提供也不包含任何官方固件、官方音频素材或厂商应用文件。使用本工具修改设备数据存在一定风险，请自行承担后果。
>
> Independent and unofficial project. Not affiliated with, endorsed by, or sponsored by OPPO, OnePlus, or HeyTap. Trademarks are used solely to describe device compatibility. For personal device interoperability research only; use at your own risk.

这是一个运行在 Windows PC 上的命令行工具链：将用户自己的 8 段音频打包为 **OPPO Enco X3** 支持的提示音容器（OPKG → `prompt_verf` → SBC 帧），按设备规则重算全部校验值，并通过 Bluetooth RFCOMM（OPOv1 协议）上传并应用到耳机。

## 支持情况与已知限制

- **已验证设备**：OPPO Enco X3（productId `0x067410`，固件版本 `143`）
- **验证状态**：自定义音频包可完成上传与启用，经过多次放入充电盒、休眠唤醒及 App 切换降噪模式后仍可保留
- **限制**：
  - 仅在 Windows 11 + PowerShell 5.1 下验证；暂不提供 macOS / Linux / Android 端工具
  - 需要用户自行准备一份合法的参考底包 `.bin`（本仓库**不提供**官方包、官方音频或固件）
  - 音频总时长与槽位大小受耳机端解析与存储限制（`build_custom_on_base.py` 通过 `atempo` 提速适配，`build_enlarged_pack.py` 支持放大槽表并在超长时截断）
  - 提示音总长度受固件硬约束：`len(p) ≤ 270,372` 字节 ≈ **2,456 帧 / 19.648 秒**（已验证到该上限）；8 个槽位之间可自行分配
  - 其他 OPPO / 一加耳机型号未测试，容器或校验规则可能不同，**切勿盲目跨型号刷入**

## 目录结构

```text
.
├─ tools/
│  ├─ parse_pack.py            # 解析 OPKG 容器（只读检查）
│  ├─ build_custom_on_base.py  # 基于参考底包槽表替换 8 条音频
│  ├─ build_enlarged_pack.py   # 自定义放大槽表（取参考包各槽最大帧数）
│  ├─ patch_crc_of_image.py    # 重算 CRC32_OF_IMAGE / 尾 CRC / hashCompress / pkgHash
│  ├─ x3_tone_upload.ps1       # 执行 0x0300 → 0x0417 上传与应用流程
│  └─ x3_probe.ps1             # 只读探测（0x0100 / 0x0103 / 0x0105 / 0x0121）
├─ docs/
│  ├─ format.md                # OPKG / prompt_verf / SBC 容器结构说明
│  └─ checksums.md             # 5 项校验算法与验证说明
├─ examples/                   # 请自行放置测试音频（本仓库不含厂商素材）
├─ LICENSE
└─ README.md
```

## 环境依赖

| 组件 | 说明 |
| :--- | :--- |
| Windows PowerShell | 5.1（用于运行 `x3_probe.ps1` 与 `x3_tone_upload.ps1`） |
| 32feet.NET | `InTheHand.Net.Bluetooth.dll`（放入 `tools/lib/` 或通过 `-BtDll` 指定） |
| Python | 3.10+（仅使用标准库） |
| ffmpeg | 需包含 SBC 编码器（`-c:a sbc -b:a 110k`） |

## 快速开始

### 1. 准备音频
将 8 段音频放入任意目录，按以下槽位命名（推荐 16 kHz / 单声道 / 16-bit WAV，其他格式会由 ffmpeg 自动转码）：

| 文件名 | 槽位 ID | 对应场景 |
| :--- | :--- | :--- |
| `id_10.wav` | `10` | 降噪关（普通模式） |
| `id_9.wav` | `9` | 降噪开 |
| `id_16.wav` | `16` | 连接成功 |
| `id_38.wav` | `38` | 游戏模式关 |
| `id_37.wav` | `37` | 游戏模式开 |
| `id_7.wav` | `7` | 低电提醒 |
| `id_8.wav` | `8` | 低电关机 |
| `id_14.wav` | `14` | 通透模式 |

### 2. 生成包并重算校验

```powershell
# 1) 生成自定义提示音包（槽表放大版）
python tools\build_enlarged_pack.py <参考包.bin> <音频目录> out.bin

# 2) 重算全部校验字段
python tools\patch_crc_of_image.py out.bin final.bin
```

### 3. 探测与上传

```powershell
# 可选：只读探测耳机当前状态与提示音列表
powershell -File tools\x3_probe.ps1 -Mac XX:XX:XX:XX:XX:XX

# 1) 干跑检查（不向耳机发送数据）
powershell -File tools\x3_tone_upload.ps1 -File final.bin -ThemeId 1009 -ToneName "MyTone"

# 2) 实际上传并应用
powershell -File tools\x3_tone_upload.ps1 -File final.bin -ThemeId 1009 -ToneName "MyTone" -Send -Mac XX:XX:XX:XX:XX:XX
```

### 异常与恢复
若上传或校验失败，耳机通常会自动回退至默认提示音（`default`）。在官方客户端重新选择任意预设主题，或通过本工具重新应用一个合法底包即可恢复。

## 技术文档与致谢

- 容器结构见 [`docs/format.md`](docs/format.md)，校验算法见 [`docs/checksums.md`](docs/checksums.md)
- OPOv1 蓝牙通信帧格式与部分命令字定义参考了开源项目 [QuickBuds](https://github.com/spizganed/QuickBuds) 的 `OPPO-PROTOCOL.md`（GPL-3.0），本项目未复制其源代码，特此致谢

## 许可证

本项目代码与文档基于 [MIT](LICENSE) 许可证发布。

## 关于 AI 辅助说明 / AI Assistance

本项目的部分脚本、文档整理与问题排查分析借助了 AI 工具辅助完成；所有协议结论、校验公式与上传流程均已在个人实机（OPPO Enco X3，固件 143）上完成验证。

Portions of the scripts, documentation, and troubleshooting analysis in this project were developed with AI assistance. All protocol findings, checksum formulas, and upload workflows have been verified on personal hardware (OPPO Enco X3, firmware 143).
