# Enco X3 提示音包容器格式（OPKG / `prompt_verf`）

> 以下结构基于 OPPO Enco X3（productId `0x067410`，固件 `143`）样本观察与设备互操作测试整理，仅供技术交流。所有多字节整数字段除特别说明外均为**小端序（Little-Endian）**。

## 1. 整体层级

```text
OPKG 文件 (.bin)
├─ OPKG Header（魔数 4F 50 4B 47 "OPKG"）
├─ Section Header（section name = "enco_personal_prompt.bin"）
└─ Section Payload: p（prompt_verf 容器，魔数 BB 66 AA 55）
   ├─ 0x00 .. 0x23   外层封装头（36 字节）
   ├─ 0x20 .. 0x43   内层头与校验字段（含 `prompt_verf` 名称与 `CRC32_OF_IMAGE`）
   ├─ 0x44           槽位数（u32，通常为 8；部分包为 7）
   ├─ 0x48 ..        槽表（slotCount × 9 字节）
   ├─ 0x90 ..        SBC 音频帧区（N × 110 字节）
   └─ 尾部 59 字节    ASCII 元数据 + 4 字节尾 CRC32
```

## 2. 传输与命令流程（OPOv1 / RFCOMM）

- SPP UUID：`0000079A-D102-11E1-9B23-00025B00A5A5`（Enco X3 上 SDP 解析为 RFCOMM Channel 15）
- 帧格式：`AA <LEB128 TotalLen> <Slice> 00 [<Fsn>] <Cmd LE16> <Seq> <PayLen LE16> <Payload...>`
- 上传与应用序列：`0x0300 SYNC → 0x0301 START → (0x0302 DATA... → 0x0303 VERIFY) × 块 → 0x0304 VALIDATE → 0x0306 COMMIT → 0x0417 APPLY`
- 只读查询提示音列表：`0x0121`

## 3. 内层 `prompt_verf`（`p`）关键偏移

| 偏移（相对 `p`） | 长度 | 说明 |
| :--- | :--- | :--- |
| `0x00` | 4 | 魔数 `BB 66 AA 55` |
| `0x04` | 4 | `p` 总长度（`sizeCompress`） |
| `0x08` | 4 | 常见值 `0x20`（32） |
| `0x18` / `0x1C` | 4 / 4 | `len(p) - 36`（`sizeRaw`） |
| `0x28` | 16 | ASCII 名称 `"prompt_verf\0..."` |
| `0x3C` | 4 | `len(p) - 36`（即下文算法中的 `sb = stored[0x1C]`） |
| `0x40` | 4 | `CRC32_OF_IMAGE`（与 `0x0121` 列表返回值一致） |
| `0x44` | 4 | 槽位数 `N` |
| `0x48` | `N × 9` | 槽表项：`id (u8) + offset (u32) + size (u32)` |
| `0x90` | 变长 | 连续 SBC 帧，每帧 110 字节 |
| 末尾 59 字节 | 55 + 4 | `CRC32_OF_IMAGE=0x%08X` + `Build Time:YYYY/MM/DD HH:MM:SS` + `crc32(p[:-4])` |

## 4. 槽位表与场景映射（Enco X3）

槽表每项 9 字节：`<id u8><offset u32 LE><size u32 LE>`。`offset` 以 `p + 0x20` 为基准（帧起点字节 = `0x20 + offset`）；帧区起点为 `0x48 + 槽位数 × 9`（8 槽 = `0x90`，7 槽 = `0x87`）。
起始帧号 = `(0x20 + offset − 帧区起点) / 110`（8 槽即 `(offset − 112) / 110`，7 槽是 `(offset − 103) / 110`），帧数为 `size / 110`。

| 槽位 ID | 场景 |
| :--- | :--- |
| `10` | 降噪关（普通模式） |
| `9` | 降噪开 |
| `16` | 连接成功 |
| `38` | 游戏模式关 |
| `37` | 游戏模式开 |
| `7` | 低电提醒 |
| `8` | 低电关机 |
| `14` | 通透模式 |

实机验证表明：**槽表可自行放大**（不必严格沿用单个参考包的原始帧数上限），只需同步更新偏移、长度及全部校验字段。

### 长度上限（固件约束）

固件里的提示音校验包装函数（`0x101cd8`，立即数 `0x41E00`）对总长度做了检查：

```
sb = p[0x3C] = len(p) - 36
要求 sb - 0x200 ≤ 0x41E00
→ len(p) ≤ 0x42024 = 270,372 字节
→ 帧数 ≤ 2,456（每帧 110 字节 = 8 ms）
→ 总时长 ≤ 19.648 秒
```

实机验证：2,456 帧（`p` = 270,363 字节）的包可正常上传、启用，并在放入充电盒后保持；只要总帧数不超过 2,456，多出来的空间可以任意分给 8 个槽位。

## 5. SBC 音频帧规格

每帧固定 **110 字节**，对应 **128 个采样点（8 ms @ 16 kHz）**：

- 采样率：`16000 Hz`
- 声道：`mono`（单声道）
- Subbands：`8`
- Blocks：`16`
- Bitpool：`51`（`0x33`）
- 帧头：`9C 31 33 <SBC_CRC>`（4 字节）+ Scale Factor（4 字节）+ 码流（102 字节）
- 帧长核验：`4 + (4 × 8 × 1) / 8 + (16 × 1 × 51) / 8 = 110` 字节

使用 ffmpeg 编码示例：

```bash
ffmpeg -i input.wav -ar 16000 -ac 1 -c:a sbc -b:a 110k output.sbc
```