# Enco X3 提示音包校验算法

本文档仅记录与容器完整性相关的数学公式，不包含任何厂商代码或固件文件。所有 CRC32 均指标准 IEEE 802.3 / `zlib.crc32`（结果 `& 0xFFFFFFFF`，小端存储）。

## 1. 校验总览

| 字段 | 位置 | 算法 | 校验时机（实测） |
| :--- | :--- | :--- | :--- |
| 尾 CRC32 | `p[-4:]` | `zlib.crc32(p[:-4])` | 最后一个 `0x0302 DATA`（不符时返 `0x11`） |
| 块 CRC32 | `0x0303 VERIFY` | `zlib.crc32(block)` | 每块传完后（默认块 36480、分片 4560） |
| 节 `hashCompress` | OPKG section header / `0x0301 START` | `sha256(p[0x20:-4])` | `0x0304 VALIDATE`（不符时返 `0x03`） |
| 外层 `pkgHash` | `file[10:42]` | `sha256(file[42:])` | 整体包头完整性（从 `pkgLen` 起至文件尾） |
| `CRC32_OF_IMAGE` | `p[0x40:0x44]` 及尾部 ASCII | 见 §2 | 放入充电盒深睡/充电后延迟复检（不符则回退 `default`） |

> 注：在 `0x0417 APPLY` 阶段还需传入整个 `.bin` 文件的字节长度与整文件标准 `zlib.crc32(file)`；而 OPKG section header 中的 `hash` 字段在实测翻转 1 bit 后仍可通过上传（建议构建时一并填为 `sha256(p[0x20:-4])` 以保持与标准格式一致）。

## 2. `CRC32_OF_IMAGE` 计算方法（Enco X3）

设 `stored` 为设备实际写入的镜像区（即 `p[0x20:]`）：

```python
import struct, zlib

def calc_crc32_of_image(p: bytes) -> int:
    stored = bytearray(p[0x20:])
    sb = struct.unpack_from("<I", stored, 0x1C)[0]  # 等价于 p[0x3C]
    window = stored[sb - 512 : sb]
    idx = window.find(b"CRC32_OF_IMAGE=0x")
    if idx < 0:
        raise ValueError("CRC32_OF_IMAGE marker not found in tail window")
    r4 = sb - 0x1EF + idx  # = marker_offset + len("CRC32_OF_IMAGE=0x") = 关键词位置 + 17
    q = bytearray(stored[:r4])
    q[0x00:0x04] = b"\x00" * 4
    q[0x08:0x24] = b"\x00" * 0x1C  # 注意：q[0x04:0x08] 保留原值，q[0x20:0x24] 即原 p[0x40:0x44] 被清零
    return zlib.crc32(q) & 0xFFFFFFFF
```

### 关键细节与验证
1. **`q[0x04:0x08]` 必须保留原值**，仅清零 `q[0x00:0x04]` 与 `q[0x08:0x24]`（即把 `p[0x40:0x44]` 的旧 CRC 占位及头内对应区域置零）。
2. **`r4` 停在 `CRC32_OF_IMAGE=0x` 之后**（不包含后面的 8 位十六进制字符串、`Build Time` 及末尾 4 字节尾 CRC）。
3. **重算顺序**：必须先将新计算出的 `CRC32_OF_IMAGE` 同步写入 `p[0x40:0x44]` 和尾部 ASCII `CRC32_OF_IMAGE=0x%08X`，再计算 `p[-4:]`、`hashCompress`、`pkgHash` 以及 `0x0417 APPLY` 的整文件 CRC32。
4. **验证结果**：6/6 个参考样本全部精确命中；按此算法重签的自定义放大槽表包已在实机通过上传、多次入盒充电与模式切换，未被清除。