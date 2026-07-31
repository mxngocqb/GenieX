# GenieX + llama.cpp trên Qualcomm QCS8550

Chạy LLM on-device trên board **QCS8550 (Kalama)** với tăng tốc **NPU (Hexagon HTP)** và
**GPU (Adreno 740)**, kèm server OpenAI-compatible.

Toàn bộ tài liệu được kiểm chứng trực tiếp trên board thật `192.168.5.254`, cài lại từ
máy trắng ngày 2026-07-30. **Mọi lệnh trong repo này đã thực sự chạy** và cho ra đúng
kết quả được chép lại.

---

## Đọc theo thứ tự

| Folder | Nội dung | Khi nào đọc |
|---|---|---|
| **[1-CaiMoiTruong](1-CaiMoiTruong/)** | Board trắng → Docker chạy được trên nhân Android → GenieX cài xong | Làm lần đầu, hoặc board vừa flash lại |
| **[2-Deploy](2-Deploy/)** | Chọn và dựng đường chạy: [CPU](2-Deploy/CPU.md) · [NPU](2-Deploy/NPU.md) · [GPU](2-Deploy/GPU.md) | Sau khi môi trường sạch |
| **[3-Test](3-Test/)** | Kiểm chứng backend, đo hiệu năng, test API, [nhật ký 11 lỗi](3-Test/nhat-ky-su-co.md) | Sau khi deploy, và mỗi khi hỏng |

---

## TL;DR — board đã cài xong

```sh
ssh root@192.168.5.254                     # mật khẩu root của board

geniex --version                           # v0.3.17 / QAIRT v2.45.0.260326
geniex list                                # model đã cache

geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  -c npu --think=false --max-tokens 128 \
  -p "What is Edge AI? Answer in one sentence."
```

Hai server chạy song song, cả hai tự khởi động cùng máy:

```sh
curl http://192.168.5.254:18181/v1/models   # NPU  — GenieX
curl http://192.168.5.254:18182/health      # GPU  — llama.cpp
```

---

## Kết quả đo được

Qwen3-0.6B Q4_0, đo trên board:

| Đường | Prefill | Decode | Trạng thái |
|---|---|---|---|
| **GPU** — Adreno 740, llama.cpp đã vá | **710,8 t/s** | 28,6 t/s | ✅ nhanh nhất ở prefill |
| **NPU** — Hexagon HTP0, GenieX | 284,4 t/s | 30,7 t/s | ✅ cân bằng nhất |
| **CPU** — 3 core lớn (`taskset -c 3,4,5`) | 59,4 t/s | **37,7 t/s** | ✅ nhanh nhất ở decode |
| CPU — không giới hạn core | — | — | ☠️ mất mạng, reset nguồn vật lý |

Không có đường nào thắng tuyệt đối: **GPU thắng prefill** (12× so với CPU), **CPU 3 core
lớn thắng decode** (hơn NPU 23%), **NPU cân bằng nhất và ít phụ thuộc nhất**.

> ⚠️ **Không chạy CPU mà không giới hạn core.** 6 thread trên đúng 6 core khiến nhân
> Android và `netd` không còn CPU → board mất mạng hoàn toàn, **không tự phục hồi** (đã
> theo dõi 25 phút), phải reset nguồn vật lý. Luôn chừa cụm core nhỏ:
> `taskset -c 3,4,5`. Chi tiết: [2-Deploy/CPU.md](2-Deploy/CPU.md).

---

## Ba điều đáng chú ý nhất

**1. Ghi chép cũ trên board đã lạc hậu.** `/opt/edge_ai_port/docs/phu-luc-geniex-llm.md`
kết luận "trên QCS8550, LLM chỉ chạy được CPU". Sai — NPU chạy được qua **plugin
`llama_cpp` + backend HTP** (không phải qua runtime `qairt`, vốn không có bundle cho
qcs8550).

**2. Affinity guard không có sẵn ở đâu cả.** `libgeniex-affinity-guard.so` không nằm
trong image GenieX, không có trong gói apt nào. Board trắng **bắt buộc phải tự build**
từ [1-CaiMoiTruong/geniex-affinity-guard.c](1-CaiMoiTruong/geniex-affinity-guard.c),
nếu không thì NPU chết hoặc treo.

**3. GPU hỏng vì một bug upstream của llama.cpp, không phải của GenieX.** Adreno 740 báo
VRAM đúng 1024 MiB — bằng **chằn chặn** margin an toàn 1 GiB của backend OpenCL — nên nó
báo "còn trống 0 byte", llama.cpp chia cho 0, tạo NaN, rồi truy cập vượt biên mảng. Vá
bằng [2-Deploy/llama-cpp-opencl-zero-free-mem.patch](2-Deploy/llama-cpp-opencl-zero-free-mem.patch)
là GPU chạy. Bug ảnh hưởng mọi thiết bị OpenCL có VRAM ≤ 1 GiB.

---

## Môi trường đã kiểm chứng

| Thành phần | Giá trị |
|---|---|
| Board | QCS8550 / `QCS_KALAMAP`, soc_id `603`, hostname `kalama` |
| Kernel | `5.15.170-qki-consolidate-android13` (**nhân Android**), aarch64 |
| OS | Ubuntu 22.04.2 LTS (jammy), arm64 |
| CPU | 6 core **không đồng nhất**: 3× A510 @2016 + A715 @2803 + A710 @2803 + **X3 @3187** |
| RAM / Disk | 14 GiB / 114 GB |
| Docker | `docker-ce` 29.6.2, `containerd.io` 2.2.6 |
| runc dùng thật | **1.2.7** (cài tay — bản đi kèm không chạy được) |
| GenieX | CLI v0.3.17, QAIRT v2.45.0.260326, llama_cpp `ae9291e` |
| llama.cpp | `e1a1abb` tự build, `-DGGML_OPENCL=ON`, đã vá |
| NPU | Hexagon **HTP v73** (`libQnnHtpV73Stub.so`), device `HTP0` |
| GPU | **Adreno 740**, OpenCL 3.0, 6 CU, 1024 MiB |

---

## Vì sao GenieX phải chạy trong Docker

Bản GenieX build sẵn cho host đòi **GLIBC 2.39** / **GLIBCXX 3.4.32**, còn Ubuntu 22.04
trên board chỉ có **2.35 / 3.4.30**. Chạy native là lỗi liên kết động ngay.

Giải pháp: chạy GenieX trong container (đã có glibc mới), rồi **bind-mount thư viện
Qualcomm của host vào container** để phần NPU vẫn nói chuyện được với driver thật.

```
┌─────────────────────── container qualcomm/geniex ───────────────────────┐
│  geniex CLI  +  plugin llama_cpp / qairt   (glibc 2.39)                 │
│  LD_LIBRARY_PATH=/opt/geniex:/opt/qcom-lib:/opt/qti/usr/lib             │
│  LD_PRELOAD=/opt/geniex/libgeniex-affinity-guard.so                     │
└───────┬─────────────────┬──────────────────┬────────────────────────────┘
        │ bind mount      │ bind mount       │ bind mount
   /usr/lib          /opt/qti      libOpenCL.so.adreno
   (libQnn*.so,      (userspace     (Adreno GPU OpenCL)
    libcdsprpc.so)    QTI libs)
        │
   --privileged  →  /dev/adsprpc-smd, /dev/dma_heap, /dev/kgsl-3d0
```

Ba thứ **bắt buộc** để NPU chạy được:

1. `--privileged` — cần `/dev/adsprpc-smd*` (FastRPC tới cDSP) và `/dev/dma_heap`.
2. Mount `/usr/lib` của host → `/opt/qcom-lib` (chứa `libQnnHtp*.so`, `libcdsprpc.so`).
3. `libgeniex-affinity-guard.so` qua `LD_PRELOAD` — vô hiệu hoá các lời gọi ghim CPU
   affinity mà nhân Android từ chối.

Đường GPU thì ngược lại: llama.cpp chạy **native** trên host, không cần container, vì
nó tự build nên khớp glibc sẵn.

---

## Toàn bộ file trong repo

| File | Folder | Dùng để |
|---|---|---|
| [geniex-wrapper.sh](1-CaiMoiTruong/geniex-wrapper.sh) | 1 | Cài `/usr/local/bin/geniex` |
| [geniex-affinity-guard.c](1-CaiMoiTruong/geniex-affinity-guard.c) | 1 | Shim LD_PRELOAD — **bắt buộc**, tự build |
| [geniex-serve.sh](2-Deploy/geniex-serve.sh) | 2 | Server GenieX có publish cổng |
| [geniex-server.service](2-Deploy/geniex-server.service) | 2 | systemd — NPU server (18181) |
| [llama-cpp-opencl-zero-free-mem.patch](2-Deploy/llama-cpp-opencl-zero-free-mem.patch) | 2 | Vá llama.cpp cho GPU Adreno |
| [llama-gpu-server.service](2-Deploy/llama-gpu-server.service) | 2 | systemd — GPU server (18182) |
| [geniex-check.sh](3-Test/geniex-check.sh) | 3 | Preflight 13 mục |
| [clprobe.c](3-Test/clprobe.c) | 3 | Dò OpenCL độc lập |
| [nhat-ky-su-co.md](3-Test/nhat-ky-su-co.md) | 3 | Nhật ký 11 lỗi + bài thực hành |

---

## Tham khảo trên thiết bị

| Đường dẫn | Nội dung |
|---|---|
| `/usr/local/bin/geniex` | Wrapper Docker |
| `/usr/local/bin/geniex-serve.sh`, `geniex-check.sh` | Script server + preflight |
| `/usr/local/lib/geniex/libgeniex-affinity-guard.so` | Shim LD_PRELOAD (tự build) |
| `/usr/local/sbin/runc-1.2.7` | runc tương thích nhân Android |
| `/etc/docker/daemon.json` | Khai báo `default-runtime` |
| `/etc/systemd/system/geniex-server.service` | NPU server |
| `/etc/systemd/system/llama-gpu-server.service` | GPU server |
| `/opt/llama.cpp/bin/` | llama.cpp đã vá (`llama-cli`, `llama-bench`, `llama-server`) |
| `/root/llama.cpp/` | Mã nguồn llama.cpp đã áp patch |
| `/data/geniex/` | Cache model + `config.json` |
| `/opt/qti/usr/lib/` | Userspace QTI (OpenCL Adreno) |
# GenieX
