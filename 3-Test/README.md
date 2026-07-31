# 3 — Test

Kiểm chứng hệ thống chạy đúng: backend **thật sự** được dùng, hiệu năng bao nhiêu, API
trả lời được không. Và khi hỏng thì chẩn đoán ở đâu.

Nguyên tắc xuyên suốt folder này: **đừng tin cờ, hãy tin log và số đo.** Cờ `-c npu`
không đảm bảo NPU được dùng — runtime có thể âm thầm fallback về CPU mà không báo gì.

---

## Nội dung

| Mục | Nội dung |
|---|---|
| [3.0](#30--preflight) | Preflight — kiểm tra toàn bộ điều kiện trước khi chạy model |
| [3.1](#31--kiểm-chứng-backend-thật-sự-được-dùng) | Kiểm chứng backend thật sự được dùng |
| [3.2](#32--đo-hiệu-năng) | Đo hiệu năng (benchmark) |
| [3.3](#33--test-api) | Test API hai server |
| [3.4](#34--kết-quả-chuẩn-để-đối-chiếu) | Kết quả chuẩn để đối chiếu |
| [3.5](#35--quy-trình-chẩn-đoán-5-tầng) | Quy trình chẩn đoán 5 tầng |
| [nhat-ky-su-co.md](nhat-ky-su-co.md) | **11 lỗi thực tế** — log nguyên văn, cách chẩn đoán, bài thực hành |

File trong folder này:

| File | Dùng để |
|---|---|
| [geniex-check.sh](geniex-check.sh) | Preflight 13 mục: Docker, /dev NPU, thư viện QNN, config, wrapper |
| [clprobe.c](clprobe.c) | Dò OpenCL độc lập — tách bạch lỗi driver khỏi lỗi phần mềm |

---

## 3.0 — Preflight

Chạy **trước khi** đụng tới model. Rẻ hơn nhiều so với việc debug ngược từ một lỗi
inference khó hiểu.

```sh
geniex-check.sh
```

✅ Phải ra 13 dòng `PASS` và `All checks passed`:

```
PASS  docker service                     active
PASS  docker can run containers          hello-world ok
PASS  geniex image present               qualcomm/geniex:latest
── npu / gpu devices ──────────────────────────
PASS  fastrpc (cDSP) device              /dev/adsprpc-smd
PASS  dma-buf heap                       /dev/dma_heap
PASS  adreno gpu device                  /dev/kgsl-3d0
── qualcomm host libraries ────────────────────
PASS  QNN HTP v73 stub                   /usr/lib/libQnnHtpV73Stub.so
PASS  fastrpc client lib                 /usr/lib/libcdsprpc.so
PASS  adreno opencl                      /opt/qti/usr/lib/libOpenCL.so.adreno
PASS  affinity guard                     /usr/local/lib/geniex/...
── geniex data dir ────────────────────────────
PASS  data directory                     /data/geniex
PASS  chipset config                     {"chipset":"qcs8550"}
── geniex wrapper ─────────────────────────────
PASS  wrapper installed / wrapper runs
```

Mỗi `FAIL` trỏ về đúng một bước trong [1-CaiMoiTruong](../1-CaiMoiTruong/README.md).
Có `FAIL` thì sửa chỗ đó, đừng đi tiếp.

### Dò OpenCL riêng (cho đường GPU)

```sh
gcc -o /root/clprobe /root/clprobe.c -lOpenCL && /root/clprobe
```

✅ Phải ra `Adreno(TM) 740`, `clCreateContext err=0`, `clCreateCommandQueue err=0`.

Giá trị của phép thử này: nó **không dính dáng gì** tới GenieX hay llama.cpp, nên phân
định dứt khoát "driver hỏng" với "phần mềm hỏng". Chính nó đã loại bỏ nửa không gian
nghi vấn khi truy bug GPU.

---

## 3.1 — Kiểm chứng backend thật sự được dùng

### NPU (GenieX)

```sh
GENIEX_LOG=info geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  --verbose -c npu --think=false --max-tokens 32 -p "Say hi." 2>&1 \
  | grep -E "Found device|Using 1 device"
```

✅ Phải thấy:

```
[ML] [.../params.cpp:202:resolve_devices] Found device: HTP0
[ML] [.../params.cpp:210:resolve_devices] Using 1 device(s): HTP0
```

`HTP0` = Hexagon Tensor Processor → NPU chạy thật. Chỉ thấy backend CPU nghĩa là đã âm
thầm fallback — quay lại kiểm tra affinity guard và `config.json`.

Với server:

```sh
docker logs geniex-server 2>&1 | grep -E "Found device|Using 1 device"
```

### GPU (llama.cpp)

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin /opt/llama.cpp/bin/llama-bench \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf -ngl 99 -p 8 -n 8
```

✅ Phải thấy dòng chọn thiết bị **và** cột `backend`:

```
ggml_opencl: device: 'QUALCOMM Adreno(TM) 740 (OpenCL 3.0 Adreno(TM) 740)'
| qwen3 0.6B Q4_0 | ... | OpenCL | 99 | ...
```

Cột `backend` ra `CPU` nghĩa là `-ngl` không có tác dụng → **đang chạy CPU**, dừng ngay
([vì sao](../2-Deploy/CPU.md)).

Với server:

```sh
journalctl -u llama-gpu-server | grep -i adreno
```

> **Đọc dòng `threadpool attached` cho đúng.** Đường NPU in
> `strict_cpu=true, poll=1000, pinned_cores=[2,3,4,5,6,7]` — đó là runtime **yêu cầu**
> ghim core, và affinity guard chính là thứ nuốt yêu cầu đó. Không phải dấu hiệu đang
> chạy CPU. (Đường `-c cpu` thì ngược lại: `strict_cpu=false, poll=50,
> pinned_cores=[none]`.)
>
> Chú ý core `6` và `7` trong danh sách — **board chỉ có `cpu0`–`cpu5`**. Runtime đang
> dùng bản đồ core của một SoC 8 nhân, và đó nhiều khả năng là lý do
> `sched_setaffinity` thất bại.

---

## 3.2 — Đo hiệu năng

### GPU — `llama-bench` (chuẩn nhất, có độ lệch chuẩn)

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin taskset -c 2,3,4 /opt/llama.cpp/bin/llama-bench \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf \
  -ngl 99 -p 128 -n 32
```

`pp128` = prefill 128 token, `tg32` = sinh 32 token.

### CPU — `llama-bench` với `-dev none`

⚠️ **Luôn kèm `taskset`.** Chừa cụm core nhỏ (`0,1,2`) cho nhân Android và `netd`:

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin taskset -c 3,4,5 /opt/llama.cpp/bin/llama-bench \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf \
  -dev none -t 3 -p 128 -n 32
```

`-dev none` ép bỏ mọi thiết bị tăng tốc → chắc chắn đo CPU thuần. Đổi `taskset -c` và
`-t` để so sánh các cụm core ([CPU.md](../2-Deploy/CPU.md)).

### NPU — qua GenieX

```sh
GENIEX_LOG=info geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  --verbose -c npu --think=false --max-tokens 64 -p "What is Edge AI?" 2>&1 \
  | grep -E "prompt speed|decode speed"
```

⚠️ Khi đo compute unit **lạ** (`gpu`, `hybrid`), luôn kèm giới hạn CPU phòng trường hợp
nó fallback về CPU và làm treo board:

```sh
docker run --rm --cpuset-cpus=2-4 ...      # GenieX
taskset -c 2,3,4 ...                        # llama.cpp
```

---

## 3.3 — Test API

```sh
# NPU server
curl http://192.168.5.254:18181/v1/models

# GPU server
curl http://192.168.5.254:18182/health
curl http://192.168.5.254:18182/v1/models
```

Sinh chữ thật:

```sh
# NPU (GenieX) — reasoning KHÔNG tắt được qua HTTP, client phải tự lọc <think>
curl http://192.168.5.254:18181/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"unsloth/Qwen3-0.6B-GGUF:Q4_0",
       "messages":[{"role":"user","content":"Say hello in one short sentence."}],
       "max_tokens":64}'

# GPU (llama.cpp) — enable_thinking:false CÓ tác dụng
curl http://192.168.5.254:18182/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen3",
       "messages":[{"role":"user","content":"What is Edge AI? One sentence."}],
       "max_tokens":200,
       "chat_template_kwargs":{"enable_thinking":false}}'
```

---

## 3.4 — Kết quả chuẩn để đối chiếu

Đo trên board `192.168.5.254`, Qwen3-0.6B Q4_0. Số của bạn lệch nhiều so với đây thì có
gì đó sai.

| Đường | Prefill | Decode | Ghi chú |
|---|---|---|---|
| GPU — Adreno 740 (llama.cpp đã vá) | **710,8 ± 29,2 t/s** | 28,6 ± 0,9 t/s | nhanh nhất ở prefill |
| NPU — HTP0 (GenieX) | 284,4 t/s | 30,7 t/s | cân bằng nhất |
| CPU — 3 core lớn `3,4,5` | 59,4 t/s | **37,7 ± 0,3 t/s** | **nhanh nhất ở decode** |
| CPU — 4 core `2,3,4,5` | 60,7 t/s | 33,0 t/s | thêm core nhỏ → decode **giảm** |
| CPU — 3 core nhỏ `0,1,2` | 11,9 t/s | 7,8 t/s | chậm gấp 5 lần cụm lớn |
| `hybrid` (GenieX) | 203,1 t/s | 30,9 t/s | không lợi gì so với `npu` |
| `gpu` (GenieX) | ❌ | ❌ | `SDKError(Model loading failed)` |
| CPU không giới hạn core | ☠️ | ☠️ | mất mạng, reset nguồn |

Model khác:

| Model | Đường | Prefill | Decode |
|---|---|---|---|
| Llama-3.2-1B Q4_0 | GPU | 510,2 ± 3,7 t/s | 31,5 ± 1,2 t/s |

Tải kéo dài (`pp512`/`tg128`) trên CPU 3 core lớn: **56,9 / 36,0 t/s**, và ping từ PC
trong suốt quá trình: **60/60 gói, 0% mất, RTT trung bình 4,5 ms**.

Độ trễ API đo thật:

| Server | Phép đo | Thời gian |
|---|---|---|
| GPU (18182) | 36 token, thinking tắt | **1,15 s** |
| NPU (18181) | request đầu, gồm nạp model | 8,2 s |

---

## 3.5 — Quy trình chẩn đoán 5 tầng

Khi có gì đó không chạy, đi **từ tầng thấp lên**, đừng nhảy thẳng vào GenieX:

```sh
# Tầng 1 — Docker daemon có sống không?
systemctl is-active docker
journalctl -u docker.service -n 40 --no-pager -l      # đọc dòng CUỐI trước

# Tầng 2 — Container có tạo được không?
docker run --rm hello-world
docker info | grep -i "default runtime"               # phải là runc-1.2.7

# Tầng 3 — Phần cứng có lộ ra không?
ls /dev/adsprpc-smd* /dev/dma_heap /dev/kgsl-3d0
/root/clprobe                                          # driver OpenCL

# Tầng 4 — Cấu hình GenieX đã đủ chưa?
geniex-check.sh

# Tầng 5 — Backend có thật sự được dùng không?
GENIEX_LOG=info geniex infer ... 2>&1 | grep "Found device"
```

### Ba nguyên tắc rút ra từ lần dựng board này

1. **Đọc log từ dòng cuối ngược lên.** Nguyên nhân gốc nằm ở cuối; hàng chục dòng
   `level=info` phía trên chỉ là nhiễu.
2. **`systemctl reset-failed` trước khi kết luận bản vá của mình sai.** systemd chặn
   `start` sau vài lần fail, khiến bản vá đúng trông như vô tác dụng.
3. **Kiểm chứng bằng thực nghiệm, đừng tin cảnh báo và cũng đừng tin tài liệu cũ.**
   Tài liệu trên chính board này từng khẳng định "QCS8550 chỉ chạy được CPU" — sai.
   Ghi chép của dự án từng khuyên runc 1.1.15 — nay cũng sai. Và kết luận "bug GenieX
   không sửa được" của chính tài liệu này cũng đã sai, cho tới khi thử build llama.cpp
   upstream.

---

## Checklist tổng — dán lên tường

```sh
iptables --version                          # (legacy)
docker info | grep -i "default runtime"     # runc-1.2.7
systemctl is-active docker geniex-server llama-gpu-server
systemctl is-enabled geniex-server llama-gpu-server
geniex-check.sh                             # All checks passed
geniex list                                 # có model
curl -s http://127.0.0.1:18181/v1/models    # NPU server
curl -s http://127.0.0.1:18182/health       # GPU server
```

Sau mỗi `apt upgrade`, kiểm tra riêng hai thứ dễ bị đặt lại ngầm: `iptables` còn
`(legacy)` không, và `default runtime` còn `runc-1.2.7` không.
