# Kế hoạch paper: Hiểu kiến trúc NPU để chuẩn bị LLM — đa nền tảng

> Bản 2, cập nhật 2026-12-05 (thay bản 1 chỉ benchmark trên QCS8550).
> Deadline hội nghị, giá thiết bị, phiên bản kiến trúc NPU (vd. HTP v7x của từng chip) ghi
> dưới đây là **ước lượng — phải kiểm tra lại** trước khi chốt.

---

## 1. Câu chuyện

> Các nghiên cứu 2025–2026 đều thấy **NPU mạnh ở prefill, yếu/thất thường ở decode**, và
> chênh lệch giữa framework tới 10× trên cùng một NPU. Nhưng chưa ai trả lời có hệ thống:
> **vì sao, theo con số kiến trúc nào, và từ đó nên chuẩn bị model ra sao trên từng NPU?**

Paper gồm 3 phần:

1. **Mổ xẻ kiến trúc NPU bằng microbenchmark** trên nhiều nền tảng → bộ tham số kiến trúc
   (roofline NPU) cho từng chip.
2. **Giải thích điểm yếu của các phương pháp hiện tại** bằng chính các tham số đó.
3. **Phương pháp chuẩn bị model theo kiến trúc**: mô hình chi phí chọn cấu hình prefill/decode
   cho từng nền tảng, kiểm chứng gần với cấu hình tối ưu tìm bằng vét cạn.

Đa nền tảng biến kết luận "NPU X trên chip Y" thành **quy luật chung cho NPU** — đó là điểm
khác biệt chính so với các bài chỉ đo một hãng (gần như toàn bộ là Qualcomm).

Tiêu đề tạm: *Understanding NPUs for On-Device LLMs: A Cross-Vendor Microarchitectural
Study and Architecture-Aware Model Preparation*

---

## 2. Nền tảng

Nguyên tắc: **sâu ở 2 nền tảng, rộng ở phần còn lại.** Sâu = có profiler/SDK tầng thấp,
làm được phân tích nguyên nhân. Rộng = đo hộp đen bằng microbenchmark + LLM end-to-end.

| Tầng | Nền tảng | NPU / SDK | Vì sao chọn | Giá ước lượng |
|---|---|---|---|---|
| **Sâu** | **QCS8550** (đã có) | Hexagon HTP / QNN, Hexagon SDK, GenieX | Nền tảng chính, đã có toàn bộ hạ tầng | 0 |
| **Sâu** | **AMD Ryzen AI** (XDNA/XDNA2, mini PC) | Ryzen AI SW, driver `amdxdna` mã nguồn mở, MLIR-AIE/IRON | Stack **mở nhất** trong các NPU → phân tích tầng thấp được; kiến trúc dataflow khác hẳn Hexagon | ~600–900 USD |
| Rộng | **Intel Core Ultra** (Lunar/Arrow Lake, mini PC) | OpenVINO GenAI, Level Zero | Hãng thứ 3, Linux tốt, LLM chạy sẵn trên NPU | ~500–800 USD |
| Rộng | **Rockchip RK3588** | RKNN / RKLLM | NPU edge giá rẻ phổ biến nhất, Linux, NPU nhỏ (~6 TOPS) → đầu dưới của thang | ~150–200 USD |
| Rộng | **Snapdragon 8 Gen 3 hoặc 8 Elite** (điện thoại cũ) | QNN / Genie trên Android | Cùng họ Hexagon, **đời mới hơn** → trả lời câu hỏi "kết luận còn đúng với đời mới không" | ~300–500 USD |
| Đối chứng | **NVIDIA Jetson Orin Nano/AGX** | TensorRT-LLM, llama.cpp CUDA (+ DLA) | Mốc GPU-centric; Hydra (IISWC'26) dùng Jetson → dễ so sánh | ~250–2000 USD |
| Tuỳ chọn | Apple M-series (ANE), Hailo-10H, MediaTek APU | Core ML / HailoRT / NeuroPilot | Nếu có sẵn hoặc mượn được | — |

Tối thiểu khả thi cho bản workshop: **QCS8550 + AMD Ryzen AI + RK3588** (3 hãng, 2 sâu).
Bản đầy đủ: thêm Intel, điện thoại Snapdragon đời mới, Jetson.

Trên mỗi nền tảng có CPU và GPU tích hợp → luôn đo **NPU vs CPU vs GPU trên cùng chip**.

---

## 3. Phần 1 — Bộ microbenchmark kiến trúc (chạy được trên mọi nền tảng)

Định nghĩa một tập **primitive trừu tượng**, cài đặt cho từng SDK:

| Primitive | Đo cái gì | Liên quan |
|---|---|---|
| GEMM quét shape (M = 1…4096, K/N theo hidden size thật) | Peak thực tế theo INT8 / INT16 / FP16 / W4A16; điểm gãy theo M | Prefill (M lớn) vs decode (M = 1) |
| GEMV / M nhỏ | Băng thông DDR hiệu dụng, hiệu suất khi M = 1–8 | Decode, speculative / batch nhỏ |
| Bộ nhớ trên chip (VTCM / L2 / tile memory) | Dung lượng hữu dụng, băng thông, điểm tràn | Kích thước tile, chunk |
| Độ trễ dispatch (FastRPC / driver call) | Chi phí cố định mỗi lần gọi NPU | Overhead mỗi token khi decode |
| Đổi graph / nạp context | Chi phí chuyển prefill ↔ decode graph | Chuyển pha |
| Op không phải GEMM: softmax, layernorm/RMSNorm, RoPE, SiLU | Thông lượng so với GEMM; có rơi về CPU không | Attention, fallback |
| Attention đầy đủ theo độ dài context | Tỷ lệ thời gian attention vs FFN | Context dài |
| Truyền dữ liệu CPU ↔ NPU (shared memory / copy) | Chi phí chuyển KV cache, activation | Lai CPU+NPU |

Đầu ra: **bảng tham số kiến trúc** cho từng NPU (peak compute theo kiểu dữ liệu, băng thông,
dung lượng on-chip, độ trễ dispatch, chi phí đổi graph, hệ số op phi-GEMM) → roofline NPU.

Mã đặt tại `4-Paper/ubench/<platform>/`, đầu ra CSV cùng schema cho mọi nền tảng.

---

## 4. Phần 2 — Giải thích điểm yếu của phương pháp hiện tại

Mỗi điểm yếu phải quy về một tham số đo ở Phần 1, và kiểm tra trên **nhiều hãng**:

| Điểm yếu đã được báo cáo | Giả thuyết kiến trúc cần chứng minh |
|---|---|
| Decode trên NPU không nhanh hơn CPU (số của mình: CPU 37,7 vs NPU 30,7 t/s) | Decode bị chặn bởi băng thông DDR; NPU không có lợi băng thông so với CPU, còn thêm dispatch |
| Năng lượng decode của NPU có thể cao hơn CPU | NPU thức chờ bộ nhớ; chính sách ngủ/polling |
| Prefill chunk cố định lãng phí | Padding tới AR-N; điểm gãy GEMM theo M |
| Attention/softmax chậm trên NPU (~10×) | Op phi-GEMM chạy trên đơn vị vector, không dùng được khối ma trận |
| Fallback về CPU tốn hơn chạy CPU thuần | Copy + đồng bộ cache + đổi layout |
| Framework chênh tới 10× (GenieX/llama_cpp 284 t/s prefill vs GPU 710) | Framework không khớp kiến trúc: kiểu dữ liệu, kích thước tile, số lần dispatch |

Câu hỏi đa nền tảng: điểm yếu nào là **bản chất của NPU nói chung**, điểm yếu nào chỉ của
**một hãng/đời chip**? Đây là phát hiện mà bài một nền tảng không đưa ra được.

---

## 5. Phần 3 — Chuẩn bị model theo kiến trúc

Đóng góp **không phải** một kỹ thuật tối ưu mới mà là: **mô hình chi phí** (tham số Phần 1)
→ **chọn tổ hợp kỹ thuật** cho từng (nền tảng × model × kịch bản), kiểm chứng bằng vét cạn.

### Không gian lựa chọn

| Pha | Lựa chọn |
|---|---|
| **Prefill** | Kích thước chunk / AR-N (32–512), độ dài context biên dịch, lượng tử hoá (W8A8, W4A16, W8A16, INT16 activation), xử lý outlier, số phần chia graph, viết lại attention/softmax, prefill trên NPU vs GPU |
| **Decode** | W4 vs W8, lượng tử hoá KV cache, layout KV cache, dùng chung trọng số giữa graph prefill/decode, gộp nhiều bước decode để giảm dispatch, speculative decoding (dùng compute NPU đang rảnh), **decode trên CPU/GPU thay NPU** |
| **Chuyển pha** | Chi phí đổi graph, chuyển KV cache giữa khối, điểm cắt theo độ dài prompt / độ dài sinh |
| **Kịch bản** | Chat (prompt ngắn, sinh dài), RAG/tóm tắt (prompt dài, sinh ngắn), agent (nhiều lượt, KV dùng lại) |

### Kiểm chứng

- Với mỗi nền tảng: mô hình chi phí dự đoán cấu hình tốt nhất → so với cấu hình tốt nhất tìm
  bằng vét cạn (hoặc tìm kiếm rộng). Báo cáo **khoảng cách tới tối ưu** và **thứ hạng
  dự đoán vs thực tế**.
- So với baseline: cấu hình mặc định của GenieX / Genie / OpenVINO GenAI / RKLLM / Ryzen AI /
  llama.cpp.
- **Model held-out**: dựng mô hình trên một nhóm model, kiểm chứng trên model chưa thấy.
- Metric: TTFT, prefill t/s, decode t/s, năng lượng/token, RAM đỉnh, nhiệt khi chạy dài,
  **và chất lượng** (perplexity + 1–2 benchmark nhỏ) — nhanh mà sai thì không tính.

### Model

Qwen3 0.6B / 1.7B / 4B, Llama-3.2 1B / 3B, Phi-3.5/4-mini, (8B nếu RAM cho phép).
Ưu tiên model có sẵn bản chính thức cho nhiều SDK để giảm công chuyển đổi.

---

## 6. Rủi ro & cách giảm

| Rủi ro | Mức | Cách giảm |
|---|---|---|
| Tự biên dịch model bằng QNN cho HTP v73 không làm được (README: `qairt` không có bundle cho qcs8550) | **Cao** | Thử ngay tuần 1–2; nếu thất bại, Phần 3 trên Hexagon chỉ dùng lựa chọn GenieX/llama.cpp cho phép, đẩy phần sâu sang AMD |
| Công việc nổ theo số nền tảng | **Cao** | Sâu 2, rộng còn lại; primitive dùng chung schema; cắt nền tảng nếu trễ |
| SDK đóng, không chỉnh được (RKLLM, một phần OpenVINO) | Trung bình | Chỉ dùng làm điểm đo rộng; nói rõ giới hạn |
| Đo năng lượng không đồng nhất giữa nền tảng | Trung bình | Một loại power meter ở nguồn cho tất cả; telemetry nội bộ chỉ dùng bổ sung |
| Đã có người công bố microbenchmark HTP / XDNA | Trung bình | Tìm kỹ tuần 1; nếu có, định vị là đa hãng + dùng cho chuẩn bị model |
| Điều khoản SDK cấm công bố benchmark | Thấp–TB | Đọc license từng SDK tuần 1 |
| Ngân sách thiết bị | Trung bình | Bản workshop chỉ cần mua 2 máy (AMD + RK3588) |

---

## 7. Venue & timeline

Chiến lược: **workshop (3 nền tảng) → bản đầy đủ (5–6 nền tảng)**.

| Mốc | Venue (kiểm tra CFP thật) | Nội dung |
|---|---|---|
| ~ T2–T4/2027 | EdgeSys @ EuroSys, EMDL @ MobiSys, hoặc arXiv | Phần 1 + 2 trên QCS8550, AMD, RK3588 |
| ~ T4–T5/2027 | **IISWC 2027** (Hydra đã được nhận ở IISWC'26) | Đủ 3 phần, 5–6 nền tảng |
| Sau đó | MobiSys / SenSys / ACM TECS | Nếu Phần 3 đủ mạnh |

| Giai đoạn | Việc |
|---|---|
| **Tuần 1–2** | Tìm related work microbenchmark NPU; đọc license SDK; **thử biên dịch QNN cho HTP v73**; đặt mua AMD Ryzen AI mini PC + RK3588 + power meter |
| **Tuần 3–6** | Viết primitive microbenchmark, chạy trên QCS8550 trước, rồi AMD, RK3588; chốt schema CSV |
| **Tuần 7–9** | Phần 2: đo LLM end-to-end, đối chiếu với tham số kiến trúc; phân tích nguyên nhân bằng profiler (Hexagon, AMD) |
| **Tuần 10–12** | Viết bản workshop (Phần 1 + 2) → nộp + arXiv |
| **Tuần 13–18** | Thêm Intel, điện thoại Snapdragon đời mới, Jetson; dựng mô hình chi phí; vét cạn không gian lựa chọn |
| **Tuần 19–22** | Kiểm chứng held-out, chất lượng, năng lượng; viết bản đầy đủ → IISWC |

---

## 8. Lưu ý chung

- **Tái lập được**: ghi phiên bản SDK, driver, firmware, kernel, governor của mọi nền tảng;
  mọi hình trong paper sinh từ CSV bằng script.
- **Double-blind**: tạo bản artifact ẩn danh; repo hiện có IP board và ghi chú cá nhân.
- **An toàn khi đo trên QCS8550**: luôn giới hạn core CPU (`taskset` / `--cpuset-cpus`) — chạy
  CPU không giới hạn làm sập board (xem [2-Deploy/CPU.md](../2-Deploy/CPU.md)).
- Gửi bản vá OpenCL zero-free-mem lên llama.cpp upstream (đóng góp phụ, có link trích dẫn).

---

## 9. Việc cần làm tuần này

- [ ] Tìm bài đã microbenchmark Hexagon HTP / AMD XDNA / Intel NPU
- [ ] Thử chuyển + biên dịch Qwen3-0.6B bằng QNN SDK thành context binary cho HTP v73
- [ ] Kiểm tra Hexagon SDK profiler / sysMonApp chạy được trên board
- [ ] Chốt danh sách mua: AMD Ryzen AI mini PC, RK3588, power meter
- [ ] Đọc license benchmark của QNN, Ryzen AI, OpenVINO, RKLLM
- [ ] Xác nhận deadline EdgeSys/EMDL/IISWC 2027
