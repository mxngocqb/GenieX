# 1 — Cài môi trường

Đưa board QCS8550 (Kalama) từ **máy trắng** tới trạng thái **sẵn sàng chạy model**:
Docker hoạt động trên nhân Android, GenieX cài xong, preflight sạch.

Xong folder này thì sang [2-Deploy](../2-Deploy/) để chọn và dựng đường chạy
(CPU / NPU / GPU).

**Thời gian:** 30–45 phút, phần lớn là chờ tải image 401 MB.

**Cần có:** board đã cắm mạng và có Internet, biết IP + mật khẩu root; một PC Linux/WSL.

Ký hiệu: 💻 = chạy trên **PC**, 📟 = chạy trên **board**.

---

## Các bước

| Bước | Nội dung | Kiểm chứng |
|---|---|---|
| [1.0](#10--chuẩn-bị-truy-cập) | Truy cập SSH bằng key | `ssh` không hỏi mật khẩu |
| [1.1](#11--cài-docker-engine) | Cài Docker Engine | `docker --version` |
| [1.2](#12--sửa-iptables-cho-nhân-android) | Sửa iptables `nft` → `legacy` | `systemctl is-active docker` |
| [1.3](#13--thay-runc-bằng-bản-tương-thích) | Thay runc 1.2.7 | `docker run hello-world` |
| [1.4](#14--kiểm-tra-userspace-qualcomm) | Kiểm tra userspace Qualcomm | các `ls` đều ra file |
| [1.5](#15--build-affinity-guard) | Build affinity guard | `nm -D` ra 3 symbol |
| [1.6](#16--kéo-image-geniex) | Kéo image GenieX | `docker images` |
| [1.7](#17--cài-wrapper-và-cấu-hình) | Cài wrapper + config chipset | `geniex --version` |
| [1.8](#18--preflight) | Preflight | `All checks passed` |

File trong folder này:

| File | Dùng để |
|---|---|
| [geniex-wrapper.sh](geniex-wrapper.sh) | Cài `/usr/local/bin/geniex` — wrapper `docker run` đủ mount cho NPU |
| [geniex-affinity-guard.c](geniex-affinity-guard.c) | Nguồn `libgeniex-affinity-guard.so` — **bắt buộc**, phải tự build |

---

## 1.0 — Chuẩn bị truy cập

📟 Vào board (ví dụ IP `192.168.5.254`, mật khẩu root do BSP đặt sẵn — hỏi người bàn
giao board, **đừng commit nó vào tài liệu**):

```sh
ssh root@192.168.5.254
```

💻 Sẽ chạy rất nhiều lệnh, nên dùng key ngay từ đầu — gõ mật khẩu **đúng một lần**:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ''    # bỏ qua nếu đã có key
ssh-copy-id root@192.168.5.254
```

✅ **Kiểm chứng** — phải in `OK` mà không hỏi gì:

```sh
ssh -o BatchMode=yes root@192.168.5.254 'echo OK'
```

📟 Xác nhận đúng loại board:

```sh
cat /sys/devices/soc0/machine     # QCS_KALAMAP
uname -r                          # 5.15.170-qki-consolidate-android13-...
nproc                             # 6
```

> Chuỗi `android13` trong tên nhân là nguyên nhân của gần như mọi rắc rối ở 1.2 và 1.3.
> Đây là nhân Android, không phải nhân Linux thường, dù userspace là Ubuntu 22.04.

---

## 1.1 — Cài Docker Engine

Bỏ qua nếu `docker --version` đã chạy được.

📟 Bản trong kho Ubuntu quá cũ, cài từ repo chính thức của Docker:

```sh
apt-get update
apt-get install -y ca-certificates curl gnupg

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=arm64 signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu jammy stable
EOF

apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
```

✅ **Kiểm chứng:**

```sh
docker --version       # Docker version 29.x
```

⚠️ **Docker vừa cài sẽ CHƯA chạy được.** `systemctl is-active docker` ra `failed` là
**đúng như dự kiến** — nhân Android thiếu hai thứ Docker cần. Bước 1.2 và 1.3 sửa việc
đó. Đừng cài lại Docker, không giúp gì.

---

## 1.2 — Sửa iptables cho nhân Android

📟 Xem lỗi thật trước, để biết mình đang sửa cái gì:

```sh
journalctl -u docker.service -n 20 --no-pager -l | tail -5
```

```
iptables v1.8.7 (nf_tables): Could not fetch rule set generation id: Invalid argument
```

**Vì sao:** Ubuntu trỏ `iptables` sang backend `nft`, nhưng nhân Android không biên
dịch `nf_tables`. Chú ý cụm `(nf_tables)` — backend tự khai tên nó ngay trong log lỗi.

```sh
update-alternatives --set iptables  /usr/sbin/iptables-legacy
update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
```

✅ **Kiểm chứng:**

```sh
iptables --version     # phải in: iptables v1.8.7 (legacy)
```

📟 Khởi động lại Docker. **Bắt buộc `reset-failed` trước**, nếu không systemd vẫn từ
chối dù bạn đã sửa đúng:

```sh
systemctl reset-failed docker.service
systemctl start docker
systemctl is-active docker      # active
```

> Ra `Start request repeated too quickly` nghĩa là bạn quên `reset-failed` — đó là
> systemd chặn, không phải Docker hỏng.
>
> Lỗi 1.2 **hay quay lại**: mỗi lần `apt upgrade` gói `iptables`, alternative bị đặt
> lại về `auto` → `nft` → Docker chết ở lần boot kế tiếp.

---

## 1.3 — Thay runc bằng bản tương thích

📟 Daemon sống rồi nhưng chạy container vẫn hỏng:

```sh
docker run --rm hello-world
```

```
unable to setup user: unsafe procfs detected:
openat2 fsmount:fscontext:proc/self/setgroups: no such file or directory
```

**Vì sao:** runc từ 1.2.8 trở đi dùng `openat2`/`fsmount` để dựng view procfs "sạch"
(vá nhóm CVE cuối 2025). Procfs của nhân Android không đáp ứng được. Đây là bản vá bảo
mật đúng đắn của runc — không "sửa" được, phải chọn phiên bản khác.

Đã dò thực nghiệm trên chính board này:

| runc | Kết quả |
|---|---|
| 1.1.15 | ❌ `namespace {"time" ""} does not exist` — quá cũ cho Docker 29 |
| 1.2.0 | ✅ chạy |
| **1.2.7** | ✅ **bản mới nhất còn chạy được → chọn bản này** |
| 1.2.8 → 1.3.x | ❌ `unsafe procfs detected` |

```sh
curl -fsSLo /usr/local/sbin/runc-1.2.7 \
  https://github.com/opencontainers/runc/releases/download/v1.2.7/runc.arm64
chmod +x /usr/local/sbin/runc-1.2.7
/usr/local/sbin/runc-1.2.7 --version     # runc version 1.2.7

mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'JSON'
{
  "default-runtime": "runc-1.2.7",
  "runtimes": {
    "runc-1.2.7": { "path": "/usr/local/sbin/runc-1.2.7" }
  }
}
JSON

systemctl restart docker
```

✅ **Kiểm chứng** — cả hai phải đúng:

```sh
docker info | grep -i "default runtime"    # Default Runtime: runc-1.2.7
docker run --rm hello-world                # Hello from Docker!
```

> Không đặt tên runtime là `runc` — Docker giữ tên đó cho bản built-in, không cho ghi đè.
>
> ⚠️ Đây là **đánh đổi bảo mật có ý thức**: lùi runc nghĩa là bỏ qua một số bản vá.
> Chấp nhận được trên board thí nghiệm trong mạng nội bộ; **không nên làm trên máy chủ
> nhiều người dùng**.

`crun` không thay thế được: bản 0.17 quá cũ cho OCI 1.2.1, bản 1.28 đòi cgroup `io.max`
mà nhân này không có.

Từ đây Docker hoạt động bình thường. Phần còn lại là GenieX.

---

## 1.4 — Kiểm tra userspace Qualcomm

📟 Những file này do BSP của board cung cấp, **không cài bằng apt được**. Thiếu thì
phải flash lại BSP đúng bản:

```sh
ls /dev/adsprpc-smd /dev/dma_heap /dev/kgsl-3d0
ls /usr/lib/libQnnHtpV73Stub.so /usr/lib/libcdsprpc.so
ls /opt/qti/usr/lib/libOpenCL.so.adreno
```

✅ Cả ba lệnh phải ra đường dẫn, không lệnh nào báo `No such file`.

📟 **Tạo symlink có version.** BSP cài thư viện Adreno với tên **không có version**
(`libgsl.so`), còn GenieX đi tìm tên kiểu gói deb (`libgsl.so.1`) nên báo thiếu:

```sh
cd /usr/lib
for n in libOpenCL_adreno libCB libadreno_utils libgsl \
         libllvm-qcom libllvm-qgl libllvm-glnext; do
    [ -e "$n.so" ] && ln -sfn "$n.so" "$n.so.1"
done
```

Bước này **không bắt buộc** — NPU chạy tốt kể cả khi còn cảnh báo, và nó **cũng không
làm GPU chạy được** (xem [2-Deploy/GPU.md](../2-Deploy/GPU.md)). Chỉ để dọn 7/8 dòng
cảnh báo cho dễ đọc log về sau. `libpropertyvault.so.0` không có trên board nên vẫn còn
đúng một dòng.

---

## 1.5 — Build affinity guard

⚠️ **Bước quan trọng nhất và dễ bỏ sót nhất.** `libgeniex-affinity-guard.so` **không
nằm trong image GenieX, không có trong gói apt nào**. Board trắng chắc chắn không có,
và thiếu nó thì NPU chết hoặc treo.

**Vì sao cần:** threadpool của llama.cpp ghim thread vào core cụ thể
(`strict_cpu=true, pinned_cores=[2,3,4,5,6,7]`); nhân Android từ chối, và runtime coi
đó là lỗi nghiêm trọng → tiến trình chết trước khi kịp chạm tới HTP.

💻 Đẩy mã nguồn sang board:

```sh
scp 1-CaiMoiTruong/geniex-affinity-guard.c root@192.168.5.254:/root/
```

📟 Build bằng gcc có sẵn:

```sh
mkdir -p /usr/local/lib/geniex
gcc -shared -fPIC -O2 -Wall \
    -o /usr/local/lib/geniex/libgeniex-affinity-guard.so \
    /root/geniex-affinity-guard.c
chmod 644 /usr/local/lib/geniex/libgeniex-affinity-guard.so
```

✅ **Kiểm chứng — bắt buộc, không được bỏ qua:**

```sh
nm -D --defined-only /usr/local/lib/geniex/libgeniex-affinity-guard.so | grep affinity
```

Phải thấy **đủ 3 dòng** kiểu `T`:

```
0000000000000940 T pthread_attr_setaffinity_np
0000000000000920 T pthread_setaffinity_np
0000000000000900 T sched_setaffinity
```

> Thiếu symbol nào thì `LD_PRELOAD` **im lặng không chặn** lời gọi đó — không có thông
> báo lỗi nào. Đó là lý do phải kiểm bằng `nm`, chứ không tin vào việc gcc chạy xong
> không báo gì.
>
> Build bằng gcc của host (glibc 2.35) rồi nạp vào container (glibc 2.39) là an toàn —
> symbol cũ luôn có trong glibc mới. Chiều ngược lại thì không, và đó chính là lý do
> bản GenieX native không chạy được trên board.

Đặt `GENIEX_AFFINITY_GUARD_LOG=1` để in ra mỗi lời gọi bị vô hiệu hoá khi cần soi lỗi.

---

## 1.6 — Kéo image GenieX

```sh
docker pull qualcomm/geniex:latest
```

✅ **Kiểm chứng:**

```sh
docker images | grep geniex
# qualcomm/geniex   latest   69504b1bc77e   911MB
```

📟 Với môi trường chạy thật nên **ghim theo digest**:

```sh
docker image inspect qualcomm/geniex:latest --format '{{index .RepoDigests 0}}'
```

Lưu chuỗi `sha256:...` để dùng qua `GENIEX_IMAGE` khi cần tái lập chính xác. Mỗi bản
image đổi **đồng thời** CLI, QAIRT runtime và plugin llama_cpp.

---

## 1.7 — Cài wrapper và cấu hình

`geniex` trên board là **shell script bọc `docker run`** với đầy đủ mount cho NPU,
không phải binary.

💻

```sh
scp 1-CaiMoiTruong/geniex-wrapper.sh root@192.168.5.254:/usr/local/bin/geniex
scp 3-Test/geniex-check.sh            root@192.168.5.254:/usr/local/bin/
```

📟

```sh
sed -i 's/\r$//' /usr/local/bin/geniex /usr/local/bin/geniex-check.sh
chmod +x /usr/local/bin/geniex /usr/local/bin/geniex-check.sh

mkdir -p /data/geniex
cat > /data/geniex/config.json <<'JSON'
{
  "chipset": "qcs8550"
}
JSON
```

> Copy từ Windows thì **bắt buộc** chạy `sed -i 's/\r$//'` — CRLF làm `/bin/sh` báo lỗi
> cú pháp rất khó hiểu.

✅ **Kiểm chứng:**

```sh
geniex --version
```

```
GenieX CLI Version:     v0.3.17
QAIRT Runtime Version:  v2.45.0.260326
LlamaCPP Runtime Hash:  ae9291e
```

### Biến môi trường điều chỉnh wrapper

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `GENIEX_IMAGE` | `qualcomm/geniex:latest` | Đổi image / ghim digest |
| `GENIEX_HOST_DATADIR` | `/data/geniex` | Nơi cache model trên host |
| `GENIEX_QCOM_LIBDIR` | `/usr/lib` | Thư viện Qualcomm của host |
| `GENIEX_QTI_ROOT` | `/opt/qti` | Userspace QTI |
| `GENIEX_ADRENO_OPENCL` | `$QTI_ROOT/usr/lib/libOpenCL.so.adreno` | OpenCL Adreno |
| `GENIEX_AFFINITY_GUARD` | `/usr/local/lib/geniex/libgeniex-affinity-guard.so` | Shim LD_PRELOAD |
| `GENIEX_LOG` | `warn` | `error`/`warn`/`info`/`debug` |
| `GENIEX_AFFINITY_GUARD_LOG` | `0` | `1` để in lời gọi affinity bị vô hiệu hoá |

Wrapper kiểm tra trước mọi mount và có mã thoát riêng: `64` sai đường dẫn, `66` thiếu
file/thư mục, `127` thiếu docker.

---

## 1.8 — Preflight

```sh
geniex-check.sh
```

✅ Phải ra **13 dòng `PASS`** và `All checks passed`. Có `FAIL` thì quay lại đúng bước
tương ứng, **đừng đi tiếp**.

**Cảnh báo còn lại là bình thường:**

```
warning: the following libraries were not found under /opt/qcom-lib; NPU/GPU may fail:
warning:   - libpropertyvault.so.0
```

Điều đáng nhìn là `libcdsprpc.so` và `libadsprpc.so` **không** nằm trong danh sách
thiếu — đó là đường FastRPC mà NPU dùng, và nó đã đủ.

---

## Xong bước này thì sang đâu?

| Muốn gì | Đi tiếp |
|---|---|
| Chạy model trên **NPU** (mặc định, ổn định nhất) | [2-Deploy/NPU.md](../2-Deploy/NPU.md) |
| Chạy model trên **GPU** (prefill nhanh hơn 2,5×) | [2-Deploy/GPU.md](../2-Deploy/GPU.md) |
| Hiểu vì sao **không nên** dùng CPU | [2-Deploy/CPU.md](../2-Deploy/CPU.md) |
| Gặp lỗi ở bước nào đó | [3-Test/nhat-ky-su-co.md](../3-Test/nhat-ky-su-co.md) |
