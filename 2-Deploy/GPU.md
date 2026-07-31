# 2 — Deploy: GPU (Adreno 740 qua OpenCL)

Đường **nhanh nhất cho prefill** trên board này — nhanh hơn NPU **2,5 lần**. Đổi lại
phải tự build llama.cpp và tự vá một bug upstream.

| Chỉ số | Giá trị đo thật |
|---|---|
| Thiết bị | `QUALCOMM Adreno(TM) 740`, OpenCL 3.0, 6 compute unit, 1024 MiB |
| Prefill (pp128) | **710,8 t/s** — so với 284,4 của NPU |
| Decode (tg32) | 28,6 t/s — so với 30,7 của NPU |
| Runtime | llama.cpp `e1a1abb` tự build, **đã vá** |
| Cổng server | `18182` |

---

## Vì sao không dùng `geniex -c gpu`?

Vì nó hỏng:

```
resolve_devices] Found device: GPUOpenCL
llama_model_load: error loading model:
    vector::_M_range_check: __n (which is 1) >= this->size() (which is 1)
cli error err="SDKError(Model loading failed)"
```

Và **không phải bug của GenieX** — llama.cpp upstream build tại chỗ lỗi y hệt.
Nguyên nhân là một lỗi tại biên, sai đúng một dấu `=`:

```c
// ggml/src/ggml-opencl/ggml-opencl.cpp
static const size_t opencl_extra_margin = 1024ull*1024ull*1024ull;   // 1 GiB
*total = dev_ctx->global_mem_size;                                    // Adreno 740: đúng 1024 MiB
*free  = *total > opencl_extra_margin ? *total - opencl_extra_margin : 0;
//        ^^^^^^^^^^^^^^^^^^^^^^^^^^ bằng nhau, KHÔNG lớn hơn  →  free = 0
```

```c
// src/llama-model.cpp
if (free == 0 && total == 0) { /* fallback dùng RAM host */ }  // total ≠ 0 → KHÔNG chạy
splits[0] = free;          // = 0
split_sum = 0;
splits[0] /= split_sum;    // 0/0 = NaN
// upper_bound với NaN: mọi so sánh đều false → trả về end()
devices.at(1);             // vector 1 phần tử → ném ngoại lệ
```

Adreno 740 rơi **đúng vào biên**: VRAM bằng chằn chặn margin an toàn. Bug ảnh hưởng
**mọi thiết bị OpenCL có `global_mem_size ≤ 1 GiB`**; card 2 GiB không bao giờ lộ ra.

GenieX **không vá được**: llama.cpp của nó liên kết tĩnh vào `libgeniex_plugin.so`
(không có `libllama.so` riêng). Nên đường GPU đi qua llama.cpp tự build.

Câu chuyện đầy đủ, gồm cả hai giả thuyết sai trước khi tới đúng:
[3-Test/nhat-ky-su-co.md — lỗi 11](../3-Test/nhat-ky-su-co.md).

---

## 2.6 — Xác nhận driver OpenCL lành

**Làm bước này trước.** Nếu driver hỏng thì đừng phí 25 phút build.

💻 📟

```sh
scp 3-Test/clprobe.c root@192.168.5.254:/root/                   # PC
gcc -o /root/clprobe /root/clprobe.c -lOpenCL && /root/clprobe   # board
```

✅ Phải thấy:

```
platform[0] = QUALCOMM Snapdragon(TM)
device[0] name=QUALCOMM Adreno(TM) 740
          version=OpenCL 3.0 Adreno(TM) 740
          global_mem=1024 MiB  compute_units=6
          clCreateContext err=0
          clCreateCommandQueue err=0
```

Chương trình này không dính dáng gì tới GenieX hay llama.cpp — nó chứng minh **phần
cứng và driver lành**, tách bạch hẳn khỏi tầng phần mềm.

---

## 2.7 — Build llama.cpp đã vá

💻

```sh
scp 2-Deploy/llama-cpp-opencl-zero-free-mem.patch root@192.168.5.254:/root/
```

📟 (khoảng 20–25 phút)

```sh
apt-get install -y cmake                  # git và gcc đã có sẵn trên board
git clone --depth 1 https://github.com/ggml-org/llama.cpp /root/llama.cpp
cd /root/llama.cpp
git apply /root/llama-cpp-opencl-zero-free-mem.patch

cmake -B build -DCMAKE_BUILD_TYPE=Release -DGGML_OPENCL=ON \
      -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF

nice -n 10 cmake --build build --target llama-cli llama-bench llama-server -j3

mkdir -p /opt/llama.cpp/bin && cp -a build/bin/. /opt/llama.cpp/bin/
```

> ⚠️ **`-j3` chứ không phải `-j6`.** Board chỉ có 6 core và phải chia với nhân Android
> cùng `netd`. Dùng hết core khi build có nguy cơ lặp lại đúng sự cố mất mạng của
> `-c cpu` ([CPU.md](CPU.md)).

Cấu hình đúng sẽ in `-- Including OpenCL backend` ở bước `cmake -B build`.

### Nội dung patch

```diff
-    for (size_t i = 0; i < n_devices(); ++i) {
-        splits[i] /= split_sum;
+    if (split_sum == 0.0f) {
+        // no device reported any usable free memory (e.g. the OpenCL backend returns 0
+        // for devices at or below its safety margin). dividing by the sum would produce
+        // NaN splits, which makes the upper_bound below return end() and the subsequent
+        // devices.at() throw. fall back to an even split across the devices instead.
+        for (size_t i = 0; i < n_devices(); ++i) {
+            splits[i] = float(i + 1) / n_devices();
+        }
+    } else {
+        for (size_t i = 0; i < n_devices(); ++i) {
+            splits[i] /= split_sum;
+        }
     }
```

Patch này gửi ngược lên upstream được — nó sửa cho mọi thiết bị OpenCL nhỏ VRAM, không
riêng Adreno.

---

## 2.8 — Chạy thử và đo

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin taskset -c 2,3,4 /opt/llama.cpp/bin/llama-bench \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf \
  -ngl 99 -p 128 -n 32
```

✅ Phải thấy dòng chọn thiết bị và cột `backend = OpenCL`:

```
ggml_opencl: device: 'QUALCOMM Adreno(TM) 740 (OpenCL 3.0 Adreno(TM) 740)'

| model           |       size |   params | backend | ngl |  test |            t/s |
| qwen3 0.6B Q4_0 | 358.78 MiB | 596.05 M | OpenCL  |  99 | pp128 | 710.82 ± 29.21 |
| qwen3 0.6B Q4_0 | 358.78 MiB | 596.05 M | OpenCL  |  99 |  tg32 |  28.61 ±  0.87 |
```

Nếu cột `backend` ra `CPU` thì `-ngl` chưa có tác dụng — model đang chạy CPU, và đó là
đường **nguy hiểm** trên board này.

Chạy một lần bằng CLI:

```sh
LD_LIBRARY_PATH=/opt/llama.cpp/bin taskset -c 2,3,4 /opt/llama.cpp/bin/llama-cli \
  -m /data/geniex/models/unsloth/Qwen3-0.6B-GGUF/Qwen3-0.6B-Q4_0.gguf \
  -ngl 99 -n 32 -no-cnv -p "What is 2+2? Answer briefly."
```

---

## 2.9 — Server tự khởi động

💻

```sh
scp 2-Deploy/llama-gpu-server.service root@192.168.5.254:/etc/systemd/system/
```

📟

```sh
sed -i 's/\r$//' /etc/systemd/system/llama-gpu-server.service
systemctl daemon-reload
systemctl enable --now llama-gpu-server
```

✅ **Kiểm chứng:**

```sh
systemctl is-active llama-gpu-server                 # active
curl http://127.0.0.1:18182/health                   # {"status":"ok"}
journalctl -u llama-gpu-server | grep -i adreno      # thấy dòng chọn Adreno
```

Đổi model hoặc cổng: sửa `LLAMA_MODEL` / `LLAMA_PORT` trong
`/etc/systemd/system/llama-gpu-server.service` rồi:

```sh
systemctl daemon-reload && systemctl restart llama-gpu-server
```

> Unit có `CPUAffinity=2 3 4 5` — giữ server tránh xa core 0–1 để nhân Android và
> `netd` luôn còn CPU. Đây là cùng một biện pháp phòng ngừa với sự cố `-c cpu`.

---

## 2.10 — Gọi API

llama-server dùng chuẩn OpenAI, và **tắt reasoning qua HTTP có tác dụng** — khác GenieX:

```sh
curl http://192.168.5.254:18182/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
        "model": "qwen3",
        "messages": [{"role": "user", "content": "What is Edge AI? One sentence."}],
        "max_tokens": 200,
        "chat_template_kwargs": {"enable_thinking": false}
      }'
```

Đo thật: **36 token trong 1,15 giây**.

> Bỏ `enable_thinking: false` thì Qwen3 sẽ tiêu tốn `max_tokens` cho phần suy luận và
> trả `content` rỗng nếu bị cắt giữa chừng — phần suy luận nằm ở trường
> `reasoning_content` riêng.

---

## Hạn chế của đường GPU

| Hạn chế | Chi tiết |
|---|---|
| Phải tự build | 20–25 phút, và build lại khi muốn cập nhật llama.cpp |
| Phải vá thủ công | Cho tới khi patch được nhận vào upstream |
| Không dùng được model AI Hub | Chỉ chạy GGUF; bundle `qairt` là độc quyền GenieX |
| Không có VLM qua GenieX | Muốn VLM thì dùng đường NPU |
| Decode không nhanh hơn NPU | 28,6 so với 30,7 t/s — chỉ prefill là thắng đậm |
