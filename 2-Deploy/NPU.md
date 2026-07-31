# 2 — Deploy: NPU (Hexagon HTP)

Đường **mặc định và ổn định nhất** trên QCS8550. Chạy qua GenieX trong Docker.

| Chỉ số | Giá trị đo thật |
|---|---|
| Thiết bị | `HTP0` — Hexagon Tensor Processor v73 |
| Prefill | 284,4 t/s |
| Decode | **30,7 t/s** (nhanh nhất trong 3 đường) |
| Cổng server | `18181` |

> **Ghi chép cũ trên board đã lạc hậu.** File `/opt/edge_ai_port/docs/phu-luc-geniex-llm.md`
> kết luận "trên QCS8550, LLM chỉ chạy được CPU" và `-c npu` trả `SDKError`. Sai. NPU
> chạy được nhờ ba thứ trong wrapper hiện tại: mount `/opt/qti`, mount
> `libOpenCL.so.adreno` thành `/opt/geniex/libOpenCL.so.1`, và
> `LD_PRELOAD=libgeniex-affinity-guard.so`.

---

## 2.1 — Chạy một lần (CLI)

```sh
geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  -c npu --think=false --max-tokens 128 \
  -p "What is Edge AI? Answer in one sentence."
```

Chat tương tác cần TTY:

```sh
ssh -t root@192.168.5.254
geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 -c npu
```

> Wrapper dùng `docker run -i` (không có `-t`). Muốn chat tương tác thật sự thì sửa
> wrapper thành `-it`.

### Các cờ hay dùng

| Cờ | Ý nghĩa |
|---|---|
| `-c, --compute` | `cpu`/`gpu`/`npu`/`hybrid` — mặc định `npu` |
| `-n, --ngl` | Số layer đẩy lên NPU, `-1` = tất cả |
| `--nctx` | Cửa sổ ngữ cảnh (mặc định 4096) |
| `--max-tokens` | Giới hạn token sinh ra (mặc định 2048) |
| `--think` / `--think=false` | Bật/tắt reasoning mode (mặc định bật) |
| `-s`, `-p`, `-i` | System prompt / prompt / đọc prompt từ file |
| `--stop` | Chuỗi dừng |
| `--temperature`, `--top-p`, `--top-k`, `--min-p`, `--seed` | Sampling |
| `--repetition-penalty`, `--presence-penalty`, `--frequency-penalty` | Chống lặp |
| `--enable-json`, `--grammar-path`, `--grammar-string` | Ràng buộc định dạng đầu ra |
| `--sliding-window` | Đẩy ngữ cảnh cũ ra khi tràn (qairt) |
| `--image-max-length` | Kích thước ảnh tối đa cho VLM (mặc định 512) |

---

## 2.2 — Server OpenAI-compatible

Wrapper `geniex` **không publish cổng**, nên dùng script riêng:

💻

```sh
scp 2-Deploy/geniex-serve.sh root@192.168.5.254:/usr/local/bin/
```

📟

```sh
sed -i 's/\r$//' /usr/local/bin/geniex-serve.sh
chmod +x /usr/local/bin/geniex-serve.sh

geniex-serve.sh              # start: 0.0.0.0:18181, compute=npu
geniex-serve.sh logs         # xem log
geniex-serve.sh stop         # dừng
```

✅ **Kiểm chứng:**

```sh
curl http://127.0.0.1:18181/v1/models
```

```json
{"data":[{"id":"unsloth/Qwen3-0.6B-GGUF:Q4_0","object":"model","owned_by":"unsloth"}],"object":"list"}
```

### Tuỳ chỉnh

| Biến môi trường | Mặc định | Ý nghĩa |
|---|---|---|
| `GENIEX_PORT` | `18181` | Cổng nghe |
| `GENIEX_COMPUTE` | `npu` | Compute unit |
| `GENIEX_KEEPALIVE` | `300` | Giây giữ model trong RAM sau request cuối |
| `GENIEX_CONTAINER` | `geniex-server` | Tên container |
| `GENIEX_LOG` | `info` | Mức log |

```sh
GENIEX_PORT=9000 GENIEX_KEEPALIVE=60 geniex-serve.sh
```

⚠️ **Compute unit là mặc định của cả server**, đặt lúc khởi động. Client gọi
`/v1/chat/completions` **không đổi được** cho từng request — muốn đổi phải restart.

☠️ **Không bao giờ đặt `GENIEX_COMPUTE=cpu`.** Server tự khởi động cùng máy, nên board
sẽ mất mạng **mỗi lần boot** và không SSH vào sửa được nữa. Xem [CPU.md](CPU.md).

---

## 2.3 — Tự khởi động cùng máy

💻

```sh
scp 2-Deploy/geniex-server.service root@192.168.5.254:/etc/systemd/system/
```

📟

```sh
sed -i 's/\r$//' /etc/systemd/system/geniex-server.service
systemctl daemon-reload
systemctl enable --now geniex-server
```

✅ **Kiểm chứng:**

```sh
systemctl is-active geniex-server     # active
systemctl is-enabled geniex-server    # enabled
curl http://127.0.0.1:18181/v1/models
```

Quản lý về sau:

```sh
systemctl restart geniex-server               # nạp lại sau khi pull image mới
journalctl -u geniex-server -n 50 --no-pager
```

---

## 2.4 — Gọi API

```sh
curl http://192.168.5.254:18181/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
        "model": "unsloth/Qwen3-0.6B-GGUF:Q4_0",
        "messages": [{"role": "user", "content": "Say hello in one short sentence."}],
        "max_tokens": 64
      }'
```

Đo thật: request đầu **8,2 giây** (gồm nạp model), các request sau nhanh hơn nhiều nhờ
`--keepalive`.

> ⚠️ **Qwen3 mặc định bật reasoning.** Trường `content` trả về sẽ bọc phần suy luận
> trong `<think>...</think>` rồi mới tới câu trả lời. Cờ `--think=false` có tác dụng ở
> **CLI** nhưng **không** áp dụng qua HTTP với GenieX — client phải tự lọc.
> (Đường GPU qua llama-server thì `enable_thinking: false` **có** tác dụng.)

`geniex run` là client của server, nhận cùng bộ cờ như `infer`:

```sh
geniex run unsloth/Qwen3-0.6B-GGUF:Q4_0 -p "Hello" --think=false
```

---

## 2.5 — Cập nhật

```sh
docker pull qualcomm/geniex:latest
systemctl restart geniex-server
geniex --version
```

Sau mỗi `apt upgrade` hệ thống, kiểm tra lại hai thứ dễ bị đặt lại ngầm:

```sh
iptables --version                          # còn (legacy) không?
docker info | grep -i "default runtime"     # còn runc-1.2.7 không?
```

---

## Kiểm chứng NPU thật sự được dùng

Đừng tin `-c npu` mù quáng — xem [3-Test](../3-Test/README.md#31--kiểm-chứng-backend-thật-sự-được-dùng).
Tóm tắt:

```sh
GENIEX_LOG=info geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  --verbose -c npu --think=false --max-tokens 32 -p "Say hi." 2>&1 \
  | grep -E "Found device|Using 1 device"
```

```
resolve_devices] Found device: HTP0
resolve_devices] Using 1 device(s): HTP0
```
