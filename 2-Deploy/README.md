# 2 — Deploy

Chọn và dựng đường chạy model. Board QCS8550 có ba khối tính toán, và **không cái nào
thắng tuyệt đối** — mỗi cái nhanh nhất ở một việc khác nhau. Riêng CPU thì còn có thể
làm treo cả board nếu dùng sai.

Trước khi vào đây phải xong [1-CaiMoiTruong](../1-CaiMoiTruong/).

---

## Chọn đường nào?

Tất cả số liệu dưới đây **đo thật** trên board `192.168.5.254`, model
Qwen3-0.6B Q4_0:

| Đường | Prefill | Decode | Trạng thái | Tài liệu |
|---|---|---|---|---|
| **GPU** — Adreno 740 | **710,8 t/s** | 28,6 t/s | ✅ Chạy được (cần vá llama.cpp) | [GPU.md](GPU.md) |
| **NPU** — Hexagon HTP0 | 284,4 t/s | 30,7 t/s | ✅ Chạy được (mặc định) | [NPU.md](NPU.md) |
| **CPU** — 3 core lớn (`taskset -c 3,4,5`) | 59,4 t/s | **37,7 t/s** | ✅ An toàn khi giới hạn core | [CPU.md](CPU.md) |
| CPU — 3 core nhỏ (`0,1,2`) | 11,9 t/s | 7,8 t/s | ✅ An toàn nhưng chậm gấp 5 lần |  |
| CPU — **không giới hạn core** | — | — | ☠️ **Mất mạng, reset nguồn vật lý** | [CPU.md](CPU.md) |

Mỗi khối phần cứng thắng ở một việc khác nhau: **GPU thắng prefill** (12× so với CPU),
**CPU 3 core lớn thắng decode** (hơn NPU 23%), **NPU cân bằng nhất**.

> 6 core của QCS8550 **không đồng nhất**: `cpu0-2` là Cortex-A510 (2016 MHz), `cpu3-5`
> là A715/A710/**X3** (2803–3187 MHz). Chọn *core nào* quan trọng hơn chọn *bao nhiêu
> core* — xem [CPU.md](CPU.md).

### Khuyến nghị

| Tình huống | Nên dùng |
|---|---|
| Prompt dài, ưu tiên xử lý đầu vào (RAG, tóm tắt, phân loại) | **GPU** — prefill 710,8 t/s |
| Prompt ngắn, sinh nhiều chữ (chat, viết văn) | **CPU 3 core lớn** — decode 37,7 t/s |
| Cân bằng, muốn một đường duy nhất ổn định | **NPU** — 284,4 / 30,7 |
| Muốn ít phụ thuộc, dùng đồ chính hãng Qualcomm | **NPU** |
| Cần VLM hoặc model từ Qualcomm AI Hub | **NPU** (bắt buộc, GPU không có đường này) |
| Cần benchmark/nghiên cứu, muốn kiểm soát tham số llama.cpp | **GPU** (llama.cpp thuần) |
| Chạy CPU bất kỳ kiểu gì | **Luôn** giới hạn core, chừa `cpu0-2` cho kernel |

**Chạy song song cả GPU lẫn NPU được** — khác phần cứng, khác cổng, không đụng nhau.

---

## Kiến trúc hai đường

```
                        ┌──────────────────────────────┐
   cổng 18181  ───────► │  GenieX (Docker container)   │ ──► NPU  Hexagon HTP0
                        │  geniex serve -c npu         │
                        └──────────────────────────────┘

                        ┌──────────────────────────────┐
   cổng 18182  ───────► │  llama.cpp (native, đã vá)   │ ──► GPU  Adreno 740
                        │  llama-server -ngl 99        │      (OpenCL)
                        └──────────────────────────────┘
```

Vì sao hai runtime khác nhau: GenieX là đường chính hãng và là **cách duy nhất** dùng
được NPU, nhưng `-c gpu` của nó hỏng vì một bug llama.cpp mà GenieX **không vá được**
(llama.cpp liên kết tĩnh trong `libgeniex_plugin.so`). Đường GPU vì thế đi qua llama.cpp
tự build. Chi tiết trong [GPU.md](GPU.md).

---

## Trạng thái trên board hiện tại

| Cổng | Service | Backend | Tự khởi động |
|---|---|---|---|
| `18181` | `geniex-server` | NPU / HTP0 | ✅ `enabled` |
| `18182` | `llama-gpu-server` | GPU / Adreno 740 | ✅ `enabled` |

```sh
systemctl is-active geniex-server llama-gpu-server
curl http://192.168.5.254:18181/v1/models      # NPU
curl http://192.168.5.254:18182/health         # GPU
```

---

## File trong folder này

| File | Thuộc đường | Dùng để |
|---|---|---|
| [geniex-serve.sh](geniex-serve.sh) | NPU | Chạy server GenieX có publish cổng |
| [geniex-server.service](geniex-server.service) | NPU | Unit systemd, tự chạy khi boot |
| [llama-cpp-opencl-zero-free-mem.patch](llama-cpp-opencl-zero-free-mem.patch) | GPU | **Vá llama.cpp** để Adreno nạp được model |
| [llama-gpu-server.service](llama-gpu-server.service) | GPU | Unit systemd cho server GPU |

---

## Quản lý model (chung cho cả hai đường)

Model tải bằng GenieX nằm ở `/data/geniex/models/`, và llama.cpp đọc thẳng file `.gguf`
ở đó — **không cần tải hai lần**.

```sh
geniex pull unsloth/Qwen3-0.6B-GGUF:Q4_0 --model-hub hf    # GGUF từ HuggingFace
geniex list                                                 # model đã cache
geniex remove <tên>                                         # xoá một model
geniex clean                                                # xoá sạch cache

find /data/geniex -name "*.gguf"                            # đường dẫn cho llama.cpp
```

Model đang có trên board:

| Model | Kích thước | Precision |
|---|---|---|
| `unsloth/Qwen3-0.6B-GGUF` | 364 MiB | Q4_0 |
| `unsloth/Llama-3.2-1B-Instruct-GGUF` | 737 MiB | Q4_0 |

> Trên QCS8550 dùng **model GGUF từ `hf`**. Đường Qualcomm AI Hub (runtime `qairt`)
> **không có bundle cho qcs8550** — AI Hub chỉ hỗ trợ IQ-9075, SA8775P, 8 Elite,
> X Elite, X2 Elite. NPU ở đây chạy qua **plugin `llama_cpp` + backend HTP**, không
> phải qua `qairt`.

---

## Tiếp theo

Dựng xong thì sang [3-Test](../3-Test/) để kiểm chứng backend **thật sự** được dùng và
đo hiệu năng — đừng tin cờ `-c npu` hay `-ngl 99` một cách mù quáng.
