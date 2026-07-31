# 2 — Deploy: CPU

CPU trên board này **nguy hiểm khi thả tự do, nhưng hữu ích khi bị giới hạn đúng core**.
Sau khi đo thật, kết luận cũ "đừng bao giờ dùng CPU" là **quá đơn giản**.

**Tóm tắt:**

- ☠️ `geniex -c cpu` **không giới hạn core** → board mất mạng, phải reset nguồn vật lý.
- ✅ Giới hạn vào **3 core lớn** (`taskset -c 3,4,5`) → an toàn, và cho **decode nhanh
  nhất trong cả ba đường** (37,7 t/s, hơn NPU 30,7 và GPU 28,6).

---

## 2.11 — Sáu core này không giống nhau

Đây là chìa khoá của cả tài liệu. QCS8550 lộ ra 6 core **không đồng nhất**:

| Core | CPU part | Loại | Max freq | Cụm |
|---|---|---|---|---|
| `cpu0` | `0xd46` | Cortex-A510 | 2016 MHz | **nhỏ** |
| `cpu1` | `0xd46` | Cortex-A510 | 2016 MHz | **nhỏ** |
| `cpu2` | `0xd46` | Cortex-A510 | 2016 MHz | **nhỏ** |
| `cpu3` | `0xd4d` | Cortex-A715 | 2803 MHz | **lớn** |
| `cpu4` | `0xd47` | Cortex-A710 | 2803 MHz | **lớn** |
| `cpu5` | `0xd4e` | **Cortex-X3** (prime) | 3187 MHz | **lớn** |

Tự kiểm tra:

```sh
for c in /sys/devices/system/cpu/cpu[0-9]; do
    printf "%s %s MHz\n" "$(basename $c)" \
        "$(( $(cat $c/cpufreq/cpuinfo_max_freq) / 1000 ))"
done
awk '/processor|CPU part/' /proc/cpuinfo | paste - -
```

Hệ quả trực tiếp: **chọn core nào quan trọng hơn chọn bao nhiêu core.**

---

## 2.12 — Số đo thật

`llama-bench`, Qwen3-0.6B Q4_0, `-dev none` (ép chạy CPU thuần), `pp128` / `tg32`:

| Core dùng | Cụm | Threads | Prefill | Decode |
|---|---|---|---|---|
| `0,1,2` | 3× A510 (toàn nhỏ) | 3 | 11,89 t/s | 7,84 t/s |
| `2,3` | A510 + A715 | 2 | 18,57 t/s | 13,62 t/s |
| `2,3,4` | A510 + A715 + A710 | 3 | 34,00 t/s | 22,37 t/s |
| **`3,4,5`** | **A715 + A710 + X3 (toàn lớn)** | 3 | **59,43 t/s** | **37,65 t/s** |
| `2,3,4,5` | thêm A510 vào 3 core lớn | 4 | 60,72 t/s | 33,01 t/s |

Tải kéo dài trên `3,4,5` (`pp512` / `tg128`, 3 lần lặp): **56,90 / 35,95 t/s** — ổn định.

### Hai điều bất ngờ

**1. Ba core lớn nhanh gấp 5 lần ba core nhỏ** (59,4 vs 11,9 prefill). Cùng số core,
khác cụm, khác nhau 5×. Đây là lý do các phép đo "CPU 3 core" mà không nói **core nào**
là vô nghĩa.

**2. Thêm một core nhỏ vào ba core lớn làm decode CHẬM ĐI** — 37,65 → 33,01 t/s.

Đây là hiệu ứng **straggler** kinh điển của big.LITTLE: llama.cpp chia việc đều cho các
thread rồi chờ thread chậm nhất ở mỗi bước. Thêm A510 (2016 MHz) vào nhóm A715/A710/X3
(2803–3187 MHz) nghĩa là mỗi bước decode phải chờ core chậm nhất → cả nhóm bị kéo xuống.
Prefill thì gần như không đổi (59,4 → 60,7) vì nó song song theo batch, chịu được lệch.

> **Bài học:** trên chip không đồng nhất, "dùng thêm core" không đồng nghĩa với "nhanh
> hơn". Với tác vụ đồng bộ theo bước như decode, **một core chậm kéo tụt cả nhóm**.

---

## 2.13 — So với NPU và GPU

Cùng model, cùng board:

| Đường | Prefill | Decode |
|---|---|---|
| GPU — Adreno 740 | **710,8 t/s** | 28,6 t/s |
| NPU — Hexagon HTP0 | 284,4 t/s | 30,7 t/s |
| **CPU — 3 core lớn** | 59,4 t/s | **37,7 t/s** |
| CPU — 3 core nhỏ | 11,9 t/s | 7,8 t/s |

**CPU 3 core lớn cho decode nhanh nhất** — hơn NPU 23%, hơn GPU 32%. Nhưng prefill thì
thua GPU **12 lần**.

Nói cách khác: mỗi khối phần cứng thắng ở một việc khác nhau.

| Việc | Nên dùng |
|---|---|
| Prompt dài, ít sinh chữ (RAG, tóm tắt, phân loại) | **GPU** — prefill 710,8 |
| Prompt ngắn, sinh nhiều chữ (chat, viết văn) | **CPU 3 core lớn** — decode 37,7 |
| Cân bằng, muốn một đường duy nhất, ổn định | **NPU** — 284,4 / 30,7 |
| VLM, model từ AI Hub | **NPU** (bắt buộc) |

---

## 2.14 — Cách chạy CPU an toàn

**Quy tắc duy nhất: luôn chừa cụm core nhỏ (0,1,2) cho nhân Android và `netd`.**

Đó vừa là biện pháp an toàn, vừa là cấu hình cho hiệu năng tốt nhất — một sự trùng hợp
may mắn: core nhỏ vốn kéo tụt decode, nên nhường chúng cho kernel không mất gì cả.

### llama.cpp (khuyến nghị)

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin taskset -c 3,4,5 \
  /opt/llama.cpp/bin/llama-cli \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf \
  -dev none -t 3 -n 128 -no-cnv -p "Viết một đoạn về edge AI."
```

Server CPU (nếu muốn), sửa lại từ [llama-gpu-server.service](llama-gpu-server.service):
đổi `CPUAffinity=3 4 5`, bỏ `--n-gpu-layers`, thêm `--device none --threads 3`, và đổi
`LLAMA_PORT`.

### GenieX

```sh
docker run --rm -i --privileged --cpuset-cpus=3-5 \
  ... (các mount như geniex-serve.sh) ... \
  geniex infer <model> -c cpu --max-tokens 32 -p "..."
```

### Đã kiểm chứng an toàn

Chạy tải nặng liên tục trên `taskset -c 3,4,5` trong khi ping từ PC:

```
60 packets transmitted, 60 received, 0% packet loss
rtt min/avg/max/mdev = 1.201/4.535/103.733/13.108 ms
```

Mạng **không hề bị ảnh hưởng**. Đây là bằng chứng cho khuyến nghị ở trên, không phải suy
đoán.

---

## 2.15 — Sự cố mất mạng: chuyện gì đã thực sự xảy ra

### Sự việc

Chạy `geniex infer <model> -c cpu` **không giới hạn core** trên board QCS8550:

- SSH `No route to host`, ICMP 100% packet loss
- Theo dõi **hơn 25 phút**, không tự phục hồi
- Bắt buộc **reset nguồn vật lý**

### Nguyên nhân — có đính chính

Ghi chép trước đây quy cho `strict_cpu=true` ghim cả 6 core. **Đo lại trên GenieX
v0.3.17 thì không đúng như vậy.** Threadpool của đường CPU báo:

```
threadpool attached: n_threads=6, n_threads_batch=6,
                     strict_cpu=false, poll=50, pinned_cores=[none]
```

Trong khi đường **NPU** mới là đường bật ghim core:

```
threadpool attached: n_threads=6, n_threads_batch=6,
                     strict_cpu=true, poll=1000, pinned_cores=[2,3,4,5,6,7]
```

Vậy nguyên nhân hợp lý hơn là: `-c cpu` chạy **6 thread tính toán full-load trên đúng 6
core**, gồm cả 3 core nhỏ mà nhân Android và `netd` đang cần dùng. Không phải do ghim
core, mà đơn giản là **không còn core nào cho hệ thống**.

Điều này khớp với dữ liệu ở 2.12: cụm nhỏ chậm gấp 5 lần: khi 6 thread chia đều, các
thread trên core nhỏ chạy lâu hơn nhiều và giữ CPU gần như liên tục.

> ⚠️ **Tôi không đo lại trường hợp không giới hạn core**, và cũng không khuyến khích ai
> làm vậy — cái giá là một chuyến đi tới chỗ đặt board. Mọi phép đo trong tài liệu này
> đều chạy dưới `taskset`/`--cpuset-cpus`. Phần giải thích ở trên là suy luận từ số đo,
> không phải quan sát trực tiếp lúc board chết.

### Một chi tiết đáng chú ý

Dòng `pinned_cores=[2,3,4,5,6,7]` yêu cầu ghim vào **core 6 và 7 — hai core không tồn
tại** (board chỉ có `cpu0`–`cpu5`). Đây nhiều khả năng chính là lý do `sched_setaffinity`
thất bại và vì sao
[affinity guard](../1-CaiMoiTruong/README.md#15--build-affinity-guard) là bắt buộc:
runtime đang dùng bản đồ core của một SoC 8 nhân.

---

## 2.16 — Cho lớp học

⚠️ **Không đưa `-c cpu` không giới hạn vào bài thực hành.** Một lớp 30 sinh viên cùng
thử là 30 board cần reset nguồn.

Nhưng **bài thực hành có giới hạn core thì rất đáng làm** — nó dạy được nhiều thứ mà
NPU/GPU không dạy được:

| Bài | Lệnh | Sinh viên phải rút ra |
|---|---|---|
| 1 | `llama-bench -dev none -t 3` với `taskset -c 0,1,2` rồi `-c 3,4,5` | Cùng 3 core, khác cụm → chênh 5 lần |
| 2 | `taskset -c 3,4,5 -t 3` rồi `taskset -c 2,3,4,5 -t 4` | Thêm core **chậm** làm decode **giảm** — hiệu ứng straggler |
| 3 | Đọc `/proc/cpuinfo` + `cpuinfo_max_freq` | Tự lập bản đồ big.LITTLE trước khi đo |
| 4 | Ping từ PC trong lúc chạy bài 1 | Vì sao chừa cụm nhỏ cho kernel là bắt buộc |

Cả bốn bài đều an toàn vì luôn chừa ít nhất 2 core cho hệ thống.
