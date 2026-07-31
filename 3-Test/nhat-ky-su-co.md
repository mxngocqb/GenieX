# Nhật ký sự cố: dựng GenieX trên QCS8550 từ board trắng

> Đây là phần **phân tích lỗi** của [3-Test](README.md). Cần hướng dẫn cài theo từng
> bước thì xem [1-CaiMoiTruong](../1-CaiMoiTruong/README.md), cần dựng đường chạy thì
> xem [2-Deploy](../2-Deploy/README.md).

Tài liệu này ghi lại **toàn bộ lỗi thực sự đã gặp** khi cài GenieX lên board
QCS8550 `192.168.5.254` ngày 2026-07-30, theo đúng thứ tự chúng xuất hiện.

Khác với các folder khác — vốn chỉ nêu con đường đúng — tài liệu này giữ lại
**cả những ngõ cụt**. Mục tiêu là để người đọc sau (sinh viên) nhận ra lỗi khi nó xảy
ra, hiểu *vì sao* nó xảy ra, và quan trọng nhất là học được **cách chẩn đoán**, chứ
không chỉ chép lại lệnh sửa.

Mỗi mục có bố cục giống nhau: **Triệu chứng** (log nguyên văn) → **Nguyên nhân** →
**Cách sửa** → **Cách kiểm chứng** → **Bài học**.

---

## Bảng tổng hợp

| # | Lỗi | Tầng | Mức độ |
|---|---|---|---|
| [1](#lỗi-1-dockerd-không-khởi-động-được--iptables-nf_tables) | `iptables (nf_tables): Could not fetch rule set generation id` | Docker daemon | Chặn hoàn toàn |
| [2](#lỗi-2-start-request-repeated-too-quickly) | `Start request repeated too quickly` | systemd | Gây hiểu nhầm |
| [3](#lỗi-3-unsafe-procfs-detected) | `unsafe procfs detected` | runc 1.3.6 | Chặn hoàn toàn |
| [4](#lỗi-4-runc-quá-cũ--namespace-time-does-not-exist) | `namespace {"time" ""} does not exist` | runc 1.1.15 | Ngõ cụt |
| [5](#lỗi-5-runc-128-vẫn-hỏng--phải-dò-nhị-phân) | runc 1.2.8/1.2.9 vẫn `unsafe procfs` | runc | Ngõ cụt |
| [6](#lỗi-6-thiếu-libgeniex-affinity-guardso-và-không-tải-được-từ-đâu-cả) | Không có `libgeniex-affinity-guard.so` | GenieX | Chặn hoàn toàn |
| [7](#lỗi-7-cảnh-báo-thiếu-thư-viện--cái-nào-chết-người-cái-nào-không) | `warning: libraries were not found under /opt/qcom-lib` | GenieX | Nhiễu (phần lớn vô hại) |
| [8](#lỗi-8-api-vẫn-trả-về-think-dù-đã-tắt) | API trả về `<think>...</think>` | Ứng dụng | Nhẹ |
| [9](#lỗi-9-không-ssh-tự-động-được-từ-pc) | `Permission denied (publickey,password)` | Quy trình | Nhẹ |
| [10](#lỗi-10-log-tiến-trình-tải-làm-vỡ-terminal) | Log tải model đầy `\r` | Quy trình | Nhẹ |
| [11](#lỗi-11-gpu-hỏng-vì-bug-chia-cho-0-trong-llamacpp-upstream) | `-c gpu` → `vector::_M_range_check` | llama.cpp upstream | **Đã sửa** ✅ |

> Ngoài ra còn một sự cố **nặng nhất** không gặp trong phiên này mà gặp ở phiên trước:
> `-c cpu` làm board mất mạng phải reset nguồn. Xem [2-Deploy/CPU.md](../2-Deploy/CPU.md).
> **Tuyệt đối không cho sinh viên chạy `-c cpu` qua SSH.**

---

## Lỗi 1: dockerd không khởi động được — iptables nf_tables

### Triệu chứng

`systemctl start docker` thất bại. `journalctl -u docker.service` cho:

```
level=info msg="Deleting nftables IPv4 rules" error="running nft:  exit status 1"
failed to start daemon: Error initializing network controller: error obtaining
controller instance: failed to register "bridge" driver: failed to create NAT chain
DOCKER: iptables failed: iptables --wait -t nat -N DOCKER:
iptables v1.8.7 (nf_tables): Could not fetch rule set generation id: Invalid argument
 (exit status 4)
```

### Nguyên nhân

Ubuntu 22.04 mặc định trỏ lệnh `iptables` sang backend **`nft`** (nf_tables). Nhưng
nhân ở đây là **nhân Android** `5.15.170-qki-consolidate-android13`, biên dịch **không
có `nf_tables`**. Docker gọi `iptables` để dựng chain NAT → thư viện nft không nói
chuyện được với kernel → daemon bỏ cuộc ngay khi khởi tạo network controller.

Chú ý cụm `iptables v1.8.7 (nf_tables)` trong thông báo — **backend tự khai tên nó ra
ngay trong log lỗi**. Đó là manh mối quan trọng nhất.

### Cách sửa

```sh
update-alternatives --set iptables  /usr/sbin/iptables-legacy
update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
```

### Cách kiểm chứng

```sh
iptables --version         # phải in: iptables v1.8.7 (legacy)
```

Trước khi sửa, `update-alternatives --display iptables` cho thấy rõ vấn đề:

```
iptables - auto mode
  link best version is /usr/sbin/iptables-nft
  link currently points to /usr/sbin/iptables-nft
```

### Bài học

- Lỗi **hay quay lại**: mỗi lần `apt upgrade` gói `iptables`, alternative bị đặt lại về
  `auto mode` → `nft`. Đây chính là lý do board này hỏng dù trước đó đã từng chạy được.
  `update-alternatives --set` chuyển sang `manual mode` nên bền hơn `--config`, nhưng
  vẫn phải kiểm tra lại sau mỗi lần nâng cấp hệ thống.
- Đọc log **từ dòng cuối ngược lên**: dòng `failed to start daemon: ...` mới là nguyên
  nhân gốc, còn hàng chục dòng `level=info` phía trên chỉ là nhiễu.

---

## Lỗi 2: `Start request repeated too quickly`

### Triệu chứng

Sau vài lần khởi động hỏng liên tiếp, journal cho:

```
docker.service: Scheduled restart job, restart counter is at 3.
docker.service: Start request repeated too quickly.
docker.service: Failed with result 'exit-code'.
Failed to start Docker Application Container Engine.
```

Đáng nói là: kể cả khi **đã sửa xong lỗi 1**, `systemctl start docker` vẫn báo y hệt.

### Nguyên nhân

Đây **không phải lỗi của Docker**. systemd có cơ chế rate-limit khởi động lại
(`StartLimitBurst`/`StartLimitIntervalSec`). Khi một unit fail quá nhiều lần trong một
khoảng thời gian, systemd đưa unit vào trạng thái `failed` và **từ chối cả lệnh `start`
thủ công** cho tới khi được reset.

### Cách sửa

```sh
systemctl reset-failed docker.service
systemctl start docker
```

### Cách kiểm chứng

```sh
systemctl is-active docker      # active
```

### Bài học

Đây là cái bẫy kinh điển khiến người ta tưởng cách sửa của mình sai. **Luôn
`reset-failed` trước khi kết luận một bản vá không hiệu quả.** Quy tắc chung: sau khi
sửa nguyên nhân gốc của một service hay fail, chạy `reset-failed` rồi mới đánh giá.

---

## Lỗi 3: `unsafe procfs detected`

### Triệu chứng

Docker daemon đã `active`, nhưng chạy container thì:

```
docker: Error response from daemon: failed to create task for container:
failed to create shim task: OCI runtime create failed: runc create failed:
unable to start container process: error during container init:
unable to setup user: unsafe procfs detected:
openat2 fsmount:fscontext:proc/self/setgroups: no such file or directory
```

### Nguyên nhân

runc đi kèm `containerd.io` là **1.3.6**. Từ 1.2.8 trở đi, runc dùng `openat2` +
`fsopen`/`fsmount` để tự dựng một view procfs "sạch", nhằm chống các lỗ hổng lừa runc
ghi vào `/proc` giả (nhóm CVE cuối 2025). Procfs của **nhân Android** không đáp ứng
được kiểu truy cập này → runc coi procfs là "không an toàn" và từ chối tạo container.

Nói cách khác: đây là **bản vá bảo mật đúng đắn** của runc, chỉ là nhân Android không
tương thích. Không thể "sửa" runc; phải chọn phiên bản khác.

### Cách sửa

Dùng runc **1.2.7** làm `default-runtime` — xem lỗi 4 và 5 để hiểu vì sao lại là con
số này.

```sh
curl -fsSLo /usr/local/sbin/runc-1.2.7 \
  https://github.com/opencontainers/runc/releases/download/v1.2.7/runc.arm64
chmod +x /usr/local/sbin/runc-1.2.7

cat > /etc/docker/daemon.json <<'JSON'
{
  "default-runtime": "runc-1.2.7",
  "runtimes": { "runc-1.2.7": { "path": "/usr/local/sbin/runc-1.2.7" } }
}
JSON
systemctl restart docker
```

### Cách kiểm chứng

```sh
docker info | grep -i "default runtime"    # runc-1.2.7
docker run --rm hello-world                # Hello from Docker!
```

### Bài học

- Không được đặt tên runtime là `runc` trong `daemon.json` — Docker đã dùng tên đó cho
  bản built-in và sẽ không cho ghi đè.
- Đây là **đánh đổi bảo mật có ý thức**: ta cố tình lùi về runc cũ hơn, tức là bỏ qua
  một số bản vá. Chấp nhận được trên board thí nghiệm trong mạng nội bộ; **không nên
  làm vậy trên máy chủ đa người dùng**. Cần nói rõ điều này với sinh viên thay vì dạy
  "cứ hạ phiên bản là xong".

---

## Lỗi 4: runc quá cũ — `namespace {"time" ""} does not exist`

### Triệu chứng

Ghi chép cũ của dự án khuyên dùng **runc 1.1.15**. Làm đúng theo thì gặp lỗi mới:

```
docker: Error response from daemon: failed to create task for container:
failed to create shim task: OCI runtime create failed: runc create failed:
namespace {"time" ""} does not exist
```

### Nguyên nhân

Docker 29 sinh OCI spec có khai báo **time namespace**. runc 1.1.x ra đời trước khi
time namespace được hỗ trợ, nên gặp namespace lạ là bỏ cuộc.

### Cách sửa

Không sửa được — 1.1.15 là **ngõ cụt** với Docker 29. Phải dùng dòng 1.2.x.

### Bài học

**Tài liệu cũ có hạn sử dụng.** Ghi chép "dùng runc 1.1.15" từng đúng với Docker 29.1.3
trên board trước, nhưng sai với Docker 29.6.2 hiện tại. Khi một hướng dẫn cũ không chạy,
đừng cố ép nó — hãy kiểm tra lại giả định của nó còn đúng không. README của dự án đã
được sửa lại cho đúng.

---

## Lỗi 5: runc 1.2.8 vẫn hỏng — phải dò nhị phân

### Triệu chứng

Biết 1.1.15 quá cũ và 1.3.6 quá mới, câu hỏi là: **bản nào chạy được?**

### Cách làm

Thay vì đoán, đăng ký **nhiều runtime cùng lúc** trong `daemon.json` rồi thử từng cái
bằng `--runtime`. Đây là kỹ thuật đáng dạy vì nó biến việc dò phiên bản thành vài lệnh:

```sh
cat > /etc/docker/daemon.json <<'JSON'
{
  "default-runtime": "runc-1.2.0",
  "runtimes": {
    "runc-1.2.0": { "path": "/usr/local/sbin/runc-1.2.0" },
    "runc-1.2.7": { "path": "/usr/local/sbin/runc-1.2.7" },
    "runc-1.2.8": { "path": "/usr/local/sbin/runc-1.2.8" },
    "runc-1.2.9": { "path": "/usr/local/sbin/runc-1.2.9" }
  }
}
JSON
systemctl restart docker

for r in runc-1.2.9 runc-1.2.8 runc-1.2.7 runc-1.2.0; do
    echo "--- $r ---"
    docker run --rm --runtime=$r hello-world 2>&1 \
      | grep -oE "Hello from Docker!|unsafe procfs detected|namespace .* does not exist"
done
```

### Kết quả thật trên board

| runc | Kết quả |
|---|---|
| 1.1.15 | ❌ `namespace {"time" ""} does not exist` |
| 1.2.0 | ✅ `Hello from Docker!` |
| **1.2.7** | ✅ `Hello from Docker!` ← **chọn bản này** |
| 1.2.8 | ❌ `unsafe procfs detected` |
| 1.2.9 | ❌ `unsafe procfs detected` |
| 1.3.6 | ❌ `unsafe procfs detected` |

Cửa sổ tương thích là **1.2.0 – 1.2.7**. Chọn 1.2.7 vì đó là bản **mới nhất còn chạy
được** → nhiều bản vá nhất trong số các lựa chọn hợp lệ.

### Bài học

- Khi kẹp giữa "quá cũ" và "quá mới", hãy **dò nhị phân** chứ đừng đoán, và luôn chọn
  **cận trên** của khoảng chạy được.
- Sau khi chốt, **dọn sạch** các bản thử nghiệm (`rm` binary thừa, rút gọn
  `daemon.json`) — đừng để cấu hình thí nghiệm lẫn vào cấu hình chạy thật.

---

## Lỗi 6: thiếu `libgeniex-affinity-guard.so`, và không tải được từ đâu cả

### Triệu chứng

```sh
$ ls /usr/local/lib/geniex/
ls: cannot access '/usr/local/lib/geniex/': No such file or directory
```

Board trắng **không hề có** thư viện này, trong khi cả wrapper lẫn tài liệu cũ đều coi
như nó có sẵn.

### Đã thử tìm ở đâu

```sh
# Trong image GenieX? → không có
docker run --rm --entrypoint sh qualcomm/geniex:latest \
  -c 'find / -name "*affinity*" 2>/dev/null'
# chỉ ra /proc/irq/*/smp_affinity — tức là không có gì liên quan

# Trong gói apt? → không có gói nào tên geniex
dpkg -l | grep -i geniex
```

### Nguyên nhân

`libgeniex-affinity-guard.so` là **artefact phía host, không thuộc image, không thuộc
gói nào**. Trên board cũ nó tồn tại vì ai đó đã build bằng tay trước đây. Tài liệu cũ
chỉ viết "cài lại gói GenieX host" — một chỉ dẫn **không thực hiện được** trên máy trắng.

Vì sao bắt buộc phải có: threadpool của llama.cpp ghim thread vào core cụ thể
(`strict_cpu=true, pinned_cores=[2,3,4,5,6,7]`). Nhân Android từ chối các lời gọi ghim
đó, và runtime coi thất bại này là nghiêm trọng → tiến trình chết hoặc treo **trước khi
kịp chạm tới HTP**.

### Cách sửa

Tự build từ [1-CaiMoiTruong/geniex-affinity-guard.c](../1-CaiMoiTruong/geniex-affinity-guard.c):

```sh
scp 1-CaiMoiTruong/geniex-affinity-guard.c root@192.168.5.254:/root/     # trên PC

mkdir -p /usr/local/lib/geniex                                    # trên board
gcc -shared -fPIC -O2 -Wall \
    -o /usr/local/lib/geniex/libgeniex-affinity-guard.so \
    /root/geniex-affinity-guard.c
```

Nguyên lý của shim: chặn **3 lời gọi ghim** (`sched_setaffinity`,
`pthread_setaffinity_np`, `pthread_attr_setaffinity_np`) và trả về "thành công" mà
không làm gì. Cố ý **không** chặn các lời gọi **đọc** (`sched_getaffinity`) để runtime
vẫn thấy đúng 6 core.

### Cách kiểm chứng

```sh
nm -D --defined-only /usr/local/lib/geniex/libgeniex-affinity-guard.so | grep affinity
```

Phải thấy đủ 3 symbol kiểu `T` (defined, exported):

```
0000000000000940 T pthread_attr_setaffinity_np
0000000000000920 T pthread_setaffinity_np
0000000000000900 T sched_setaffinity
```

Nếu thiếu symbol nào, `LD_PRELOAD` sẽ **im lặng không chặn** lời gọi đó — không có
thông báo lỗi nào cả. Đây là lý do bước kiểm chứng bằng `nm` là bắt buộc chứ không
phải tuỳ chọn.

### Bài học

- Build bằng gcc của host (glibc **2.35**) rồi nạp vào container (glibc **2.39**) là an
  toàn, vì symbol cũ luôn tồn tại trong glibc mới. **Chiều ngược lại thì không** — đó
  chính là lý do bản GenieX native không chạy được trên board (đòi GLIBC 2.39).
- Khi tài liệu bảo "cài lại gói X" mà không có gói X nào tồn tại, hãy dừng lại và
  **kiểm chứng gói đó có thật không**, thay vì tìm cách cài một thứ không tồn tại.
- `LD_PRELOAD` hỏng thường **im lặng**. Luôn kiểm chứng bằng `nm -D`, và dùng
  `GENIEX_AFFINITY_GUARD_LOG=1` để thấy shim thực sự hoạt động.

---

## Lỗi 7: cảnh báo thiếu thư viện — cái nào chết người, cái nào không

### Triệu chứng

`geniex --version` in ra một loạt cảnh báo trông rất đáng sợ:

```
warning: the following libraries were not found under /opt/qcom-lib; NPU/GPU may fail:
warning:   - libOpenCL_adreno.so.1
warning:   - libCB.so.1
warning:   - libadreno_utils.so.1
warning:   - libgsl.so.1
warning:   - libllvm-qcom.so.1
warning:   - libllvm-qgl.so.1
warning:   - libllvm-glnext.so.1
warning:   - libpropertyvault.so.0
warning: install Qualcomm driver packages on the host (qcom-adreno1, qcom-fastrpc1).
```

### Cách đọc cho đúng

Chạy **không có mount** thì danh sách thiếu dài hơn, có cả:

```
warning:   - libcdsprpc.so
warning:   - libadsprpc.so
warning:   - libOpenCL.so.1
```

Sau khi wrapper mount đúng, ba dòng đó **biến mất**. Đây mới là điều cần nhìn:

| Thư viện | Thuộc đường | Còn thiếu? |
|---|---|---|
| `libcdsprpc.so`, `libadsprpc.so` | **FastRPC → NPU** | ✅ đã có → **NPU chạy được** |
| `libOpenCL.so.1` | mount từ `libOpenCL.so.adreno` | ✅ đã có |
| `libadreno_utils`, `libgsl`, `libllvm-*`, `libCB` | **GPU Adreno** | ❌ vẫn thiếu → GPU không chắc chạy |

Kết luận: cảnh báo còn lại là **bình thường trên board này**, chỉ ảnh hưởng đường GPU.
Muốn hết thì phải cài gói driver `qcom-adreno1` của BSP.

### Phần bổ sung: thư viện không hề thiếu, chỉ sai tên

Tìm kỹ hơn thì **tất cả** các lib bị báo thiếu đều có sẵn trên board:

```sh
$ find / -xdev -name "libgsl.so*"
/usr/lib/libgsl.so
```

Chúng chỉ **không có hậu tố `.so.1`**. Kiểm tra SONAME xác nhận:

```sh
$ readelf -d /usr/lib/libgsl.so | grep SONAME
 0x...  (SONAME)  Library soname: [libgsl.so]
```

BSP của board cài thư viện với tên **không version**, còn GenieX đi tìm tên kiểu gói
deb `qcom-adreno1` (`libgsl.so.1`). Tạo symlink là hết cảnh báo:

```sh
cd /usr/lib
for n in libOpenCL_adreno libCB libadreno_utils libgsl \
         libllvm-qcom libllvm-qgl libllvm-glnext; do
    [ -e "$n.so" ] && ln -sfn "$n.so" "$n.so.1"
done
```

Sau bước này chỉ còn **1** cảnh báo (`libpropertyvault.so.0` — thật sự không có trên
board). Nhưng xem [lỗi 11](#lỗi-11-gpu-hỏng-vì-bug-chia-cho-0-trong-llamacpp-upstream):
**việc này không làm GPU chạy được.**

### Bài học

- Thông báo gộp `NPU/GPU may fail` là kiểu cảnh báo **tệ**: nó trộn hai đường phần cứng
  độc lập vào một danh sách, khiến người đọc tưởng NPU hỏng. Cách xử lý đúng là
  **đối chiếu từng tên thư viện với đường phần cứng mà nó phục vụ**, rồi kiểm chứng
  bằng thực nghiệm (`GENIEX_LOG=info` xem có `Found device: HTP0` không).
- "Không tìm thấy thư viện" **không đồng nghĩa với "thư viện không tồn tại"**. Luôn
  `find` trước khi kết luận là thiếu — ở đây nó chỉ mang tên khác.
- **Cảnh báo không phải lỗi**, và ngược lại: dọn sạch cảnh báo **không** đồng nghĩa với
  sửa được lỗi (xem lỗi 11).

---

## Lỗi 8: API vẫn trả về `<think>` dù đã tắt

### Triệu chứng

Gọi API kèm `"chat_template_kwargs": {"enable_thinking": false}`, kết quả vẫn có phần
suy luận trong trường `content`:

```json
"content": "<think>\nOkay, the user wants a short sentence... \n</think>\n\n\"Hello, I'm here to greet you!\""
```

### Nguyên nhân

Qwen3 **mặc định bật reasoning mode**. Cờ `--think=false` hoạt động ở phía CLI
(`geniex infer`), nhưng tham số tương ứng qua HTTP không được server áp dụng như mong
đợi.

### Cách xử lý

- Phía client: cắt phần `<think>...</think>` khỏi `content` trước khi hiển thị.
- Hoặc dùng model không có reasoning mode nếu ứng dụng không cần.

### Bài học

Hành vi của **CLI** và của **HTTP API** có thể khác nhau dù cùng một runtime. Luôn kiểm
thử đúng giao diện mà ứng dụng thật sẽ dùng, đừng suy ra từ kết quả CLI.

---

## Lỗi 9: không SSH tự động được từ PC

### Triệu chứng

```
root@192.168.5.254: Permission denied (publickey,password).
```

khi chạy `ssh -o BatchMode=yes`, và trên máy không có `sshpass`.

### Nguyên nhân

Board chỉ nhận mật khẩu, mà script/tự động hoá thì không gõ mật khẩu được.

### Cách sửa

Dùng key — gõ mật khẩu **đúng một lần duy nhất**:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ''
ssh-copy-id root@192.168.5.254
ssh -o BatchMode=yes root@192.168.5.254 'echo OK'   # không hỏi mật khẩu nữa
```

### Bài học

Trước khi bắt đầu một buổi thực hành nhiều bước, **thiết lập truy cập không mật khẩu
ngay từ đầu**. Với lớp học: cấp key cho từng sinh viên thay vì chia sẻ mật khẩu root —
vừa an toàn hơn, vừa biết ai đã làm gì.

---

## Lỗi 10: log tiến trình tải làm vỡ terminal

### Triệu chứng

`tail` file log của `geniex pull` cho ra hàng trăm dòng dính nhau:

```
downloading   0% | ( 0 B/382 MB) [0s:0s][0Kdownloading   0% | (8.2 kB/382 MB)...
```

### Nguyên nhân

Thanh tiến trình dùng ký tự **carriage return `\r`** để vẽ đè lên chính nó. Khi ghi ra
file, mọi khung hình được lưu lại nối tiếp trên **một dòng vật lý**.

### Cách sửa

Đổi `\r` thành `\n` trước khi đọc:

```sh
tr '\r' '\n' < /tmp/geniex-model-pull.log | tail -3
```

### Bài học

Mẹo nhỏ nhưng dùng suốt: bất cứ khi nào log của một chương trình có thanh tiến trình
trông "vỡ", hãy nghĩ tới `tr '\r' '\n'`.

---

## Lỗi 11: GPU hỏng vì bug chia cho 0 trong llama.cpp upstream

Đây là lỗi đáng học nhất trong cả tài liệu, vì nó đi qua **hai giả thuyết sai** trước
khi tới nguyên nhân thật.

### Triệu chứng

```sh
geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 -c gpu --think=false --max-tokens 16 -p "Say hi."
```

```
resolve_devices] Found device: GPUOpenCL
resolve_devices] Using 1 device(s): GPUOpenCL
llama_model_load: error loading model:
    vector::_M_range_check: __n (which is 1) >= this->size() (which is 1)
cli error err="SDKError(Model loading failed)"
```

### Giả thuyết 1 (SAI): thiếu driver Adreno

`geniex --version` đang kêu thiếu 8 thư viện Adreno, nên nghi ngay là thiếu driver.
Đã tạo đủ symlink `.so.1` ([lỗi 7](#lỗi-7-cảnh-báo-thiếu-thư-viện--cái-nào-chết-người-cái-nào-không)):
7/8 cảnh báo biến mất, **lỗi không đổi một chữ**.

Đọc kỹ hơn thì thấy ngay lẽ ra không nên tin giả thuyết đó: `vector::_M_range_check`
là **lỗi logic C++**, còn thiếu thư viện sẽ báo `cannot open shared object file`.

### Giả thuyết 2 (SAI): bug riêng của GenieX

Đã thử loại trừ:

| Thử | Kết quả |
|---|---|
| `-c gpu -n 0` (không offload) | ✅ chạy — nhưng thực chất **không dùng GPU** |
| `-c gpu -n 1` | ❌ lỗi |
| `GGML_HEXAGON_NDEV=0` (tắt backend NPU) | ❌ lỗi |
| Đổi sang model kiến trúc khác (Llama-3.2-1B) | ❌ lỗi |

Kết luận tạm thời lúc đó: "bug trong plugin mã đóng của GenieX, không sửa được".
**Kết luận này sai** — và cái sai nằm ở chỗ chưa kiểm chứng xem lỗi có phải của GenieX
thật không.

### Bước quyết định: kiểm tra tầng dưới

Hai phép thử tách bạch phần mềm khỏi phần cứng:

**1. Driver OpenCL có lành không?** Viết chương trình dò độc lập
([clprobe.c](clprobe.c)), không dính dáng gì tới GenieX hay llama.cpp:

```
platform[0] = QUALCOMM Snapdragon(TM)
device[0] name=QUALCOMM Adreno(TM) 740
          version=OpenCL 3.0 Adreno(TM) 740
          global_mem=1024 MiB  compute_units=6
          clCreateContext err=0
          clCreateCommandQueue err=0
```

Driver **hoàn toàn lành**. Vậy lỗi nằm ở tầng phần mềm.

**2. llama.cpp upstream có lỗi không?** Build llama.cpp master tại chỗ với
`-DGGML_OPENCL=ON` rồi chạy:

```
llama_model_load: error loading model:
    vector::_M_range_check: __n (which is 1) >= this->size() (which is 1)
```

**Lỗi y hệt.** Không phải bug của GenieX — là bug của **llama.cpp upstream**. Và lần
này **có mã nguồn**.

### Nguyên nhân thật

`ggml/src/ggml-opencl/ggml-opencl.cpp`:

```c
static const size_t opencl_extra_margin = 1024ull*1024ull*1024ull;   // 1 GiB
*total = dev_ctx->global_mem_size;                                    // 1024 MiB
*free  = *total > opencl_extra_margin ? *total - opencl_extra_margin : 0;
```

Adreno 740 báo `global_mem_size` đúng **1024 MiB = 1073741824 byte**, bằng **chằn chặn**
margin. `total > margin` là **false** (bằng chứ không lớn hơn) → `free = 0`.

Rồi `src/llama-model.cpp`:

```c
if (free == 0 && total == 0) { /* fallback dùng RAM host */ }   // total ≠ 0 → KHÔNG chạy
splits[0] = free;              // = 0
split_sum = 0;
splits[0] /= split_sum;        // 0/0 = NaN
// upper_bound với NaN: mọi so sánh đều false → trả về end()
const int layer_gpu = ... ;    // = n_devices() = 1
devices.at(layer_gpu);         // vector 1 phần tử, index 1 → ném ngoại lệ
```

Cơ chế dự phòng chỉ bắt `free == 0 && total == 0`, nên lọt đúng trường hợp
`free == 0` mà `total != 0`. Bug ảnh hưởng **mọi thiết bị OpenCL có
`global_mem_size ≤ 1 GiB`** — Adreno 740 rơi đúng vào biên.

### Cách sửa

[2-Deploy/llama-cpp-opencl-zero-free-mem.patch](../2-Deploy/llama-cpp-opencl-zero-free-mem.patch)
— khi `split_sum == 0` thì chia đều cho các device thay vì tạo ra NaN.

Kết quả sau khi vá, đo bằng `llama-bench`:

| Model | Backend | Prefill (pp128) | Decode (tg32) |
|---|---|---|---|
| Qwen3-0.6B Q4_0 | **OpenCL / Adreno 740** | **710,8 t/s** | 28,6 t/s |
| Qwen3-0.6B Q4_0 | HTP0 (GenieX NPU) | 284,4 t/s | 30,7 t/s |
| Llama-3.2-1B Q4_0 | **OpenCL / Adreno 740** | 510,2 t/s | 31,5 t/s |

GPU prefill nhanh hơn NPU **2,5 lần**. Cách dựng: [2-Deploy/GPU.md](../2-Deploy/GPU.md).

GenieX thì **vẫn** không chạy được `-c gpu`: llama.cpp của nó liên kết tĩnh vào
`libgeniex_plugin.so` (không có `libllama.so` riêng) nên không vá được.

### Bài học

- **Đọc đúng loại thông báo lỗi.** `vector::_M_range_check` (lỗi logic) và
  `cannot open shared object file` (thiếu thư viện) dẫn tới hai hướng điều tra hoàn
  toàn khác nhau. Nhận sai loại là đi sai đường ngay từ đầu.
- **"Không sửa được" thường là kết luận vội.** Giả thuyết 2 nghe rất hợp lý và có 4
  phép thử ủng hộ, nhưng tất cả đều thử **bên trong** GenieX. Chỉ cần một phép thử
  **bên ngoài** (build llama.cpp upstream) là lật ngược toàn bộ kết luận.
- **Luôn tách phần cứng khỏi phần mềm bằng một phép thử tối giản.** 40 dòng C của
  `clprobe.c` chứng minh driver lành, loại bỏ hẳn một nửa không gian nghi vấn.
- **Lỗi tại biên là loại khó thấy nhất.** `total > margin` với `total == margin` — sai
  đúng một dấu `=`. Thiết bị có 2 GiB VRAM sẽ không bao giờ lộ ra bug này.
- **Chia cho 0 trong dấu phẩy động không ném lỗi, nó tạo ra NaN** — rồi NaN lặng lẽ
  làm mọi phép so sánh thành false và hỏng ở một chỗ hoàn toàn khác. Khi thấy index
  vượt biên một cách vô lý, hãy lần ngược xem có NaN ở thượng nguồn không.

---

## Quy trình chẩn đoán đề nghị cho sinh viên

Khi có gì đó không chạy, đi **từ tầng thấp lên tầng cao** — đừng nhảy thẳng vào GenieX:

```sh
# Tầng 1 — Docker daemon có sống không?
systemctl is-active docker
journalctl -u docker.service -n 40 --no-pager -l      # đọc dòng cuối trước

# Tầng 2 — Container có tạo được không?
docker run --rm hello-world
docker info | grep -i "default runtime"

# Tầng 3 — Phần cứng NPU có lộ ra không?
ls /dev/adsprpc-smd* /dev/dma_heap /dev/kgsl-3d0
ls /usr/lib/libQnnHtpV73Stub.so /usr/lib/libcdsprpc.so

# Tầng 4 — Cấu hình GenieX đã đủ chưa?
geniex-check.sh                                        # kiểm tra cả 13 mục

# Tầng 5 — NPU có thật sự được dùng không?
GENIEX_LOG=info geniex infer unsloth/Qwen3-0.6B-GGUF:Q4_0 \
  --verbose -c npu --think=false --max-tokens 32 -p "Say hi." 2>&1 \
  | grep -E "Found device|Using 1 device"
```

Ba nguyên tắc rút ra từ phiên làm việc này:

1. **Đọc log từ dòng cuối ngược lên.** Nguyên nhân gốc nằm ở cuối, phía trên chỉ là nhiễu.
2. **`reset-failed` trước khi kết luận bản vá của mình sai.** (lỗi 2)
3. **Kiểm chứng bằng thực nghiệm, không tin cảnh báo và cũng không tin tài liệu cũ.**
   Tài liệu trên chính board này từng khẳng định "QCS8550 chỉ chạy được CPU" — sai.
   Ghi chép của dự án từng khuyên runc 1.1.15 — nay cũng sai. (lỗi 4, 7)

---

## Gợi ý bài thực hành

Muốn sinh viên tự trải nghiệm chuỗi lỗi này, có thể **cố ý phá** rồi bắt sửa. Làm trên
board thí nghiệm, không phải board đang phục vụ:

| Bài | Cách tạo lỗi | Sinh viên phải tìm ra |
|---|---|---|
| 1 | `update-alternatives --set iptables /usr/sbin/iptables-nft` rồi `systemctl restart docker` | Đọc journal, nhận ra backend nft, đổi về legacy |
| 2 | Khởi động lại docker 4–5 lần khi đang hỏng | Nhận ra `Start request repeated too quickly` cần `reset-failed` |
| 3 | Xoá `default-runtime` khỏi `daemon.json` | Nhận ra runc mặc định không hợp với nhân Android |
| 4 | `mv /usr/local/lib/geniex/libgeniex-affinity-guard.so{,.bak}` | Đọc `event=missing_file` từ wrapper, build lại shim |
| 5 | Sửa `config.json` thành `"chipset": "qcs8650"` | Đối chiếu với `/sys/devices/soc0/machine` |

Đáp án và cách kiểm chứng của từng bài nằm ở các mục tương ứng phía trên.

> ⚠️ **Không đưa `-c cpu` vào bài thực hành.** Nó làm board mất mạng và phải reset
> nguồn vật lý — không phải thứ để một lớp học thử.
