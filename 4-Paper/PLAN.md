# Kế hoạch paper: Hiểu kiến trúc NPU để chuẩn bị LLM — so sánh nhiều SDK trên cùng NPU

> Bản 3, cập nhật 2026-12-05. "Nền tảng" = **SDK/framework phần mềm**, tất cả chạy trên
> **cùng một phần cứng QCS8550** (Hexagon HTP v73, Adreno 740, Kryo 6 core).
> Deadline hội nghị và khả năng chạy được của từng SDK trên Linux/QCS8550 là **ước lượng —
> phải kiểm tra lại**.

---

## 1. Câu chuyện

> Các nghiên cứu 2025–2026 thấy NPU mạnh ở prefill, yếu ở decode, và **trên cùng một NPU
> các framework chênh nhau tới 10×**. Nhưng chưa ai giải thích có hệ thống: **mỗi SDK đã
> chuẩn bị model khác nhau ở đâu, sự khác biệt đó chạm vào giới hạn kiến trúc nào, và cách
> chuẩn bị tốt nhất là gì?**

Giữ phần cứng cố định, đổi SDK → mọi khác biệt về hiệu năng là do **cách chuẩn bị và thực thi
model**, không lẫn với khác biệt phần cứng. Mỗi SDK chính là một "chiến lược chuẩn bị model"
có sẵn → một thí nghiệm tự nhiên.

Ba phần:

1. **Mổ xẻ kiến trúc HTP bằng microbenchmark** → tham số kiến trúc (roofline NPU).
2. **Mổ xẻ từng SDK**: nó chuẩn bị model thế nào (lượng tử hoá, kích thước graph/chunk, số
   lần dispatch, op nào rơi về CPU, layout KV cache…) và vì sao thắng/thua — quy về tham số
   ở Phần 1.
3. **Phương pháp chuẩn bị model theo kiến trúc**: mô hình chi phí chọn tổ hợp lựa chọn tốt
   nhất cho prefill và decode; kiểm chứng so với từng SDK và so với vét cạn.

Tiêu đề tạm: *Same NPU, 10× Apart: Dissecting LLM Software Stacks on a Mobile NPU and
Architecture-Aware Model Preparation*

### Khác gì bài gần nhất

"Is Your NPU Ready for LLMs?" (arXiv 2607.05475) đã đo 5 framework × 4 đời Snapdragon và
báo chênh lệch tới 10×. Mình khác ở chỗ: (a) **giải thích chênh lệch bằng tham số kiến trúc
đo được**, theo từng lựa chọn chuẩn bị model, không chỉ theo framework; (b) **đề xuất và kiểm
chứng** cách chuẩn bị tốt hơn; (c) nền tảng Linux edge (không phải Android). Phải đọc kỹ bài
này trước khi chốt.

---

## 2. Các SDK

| SDK / đường chạy | Khối | Ghi chú | Trạng thái trên board |
|---|---|---|---|
| **GenieX** (plugin llama_cpp + HTP) | NPU | Đang chạy: 284 t/s prefill, 30,7 decode | ✅ đã chạy |
| **QNN / QAIRT trực tiếp** (tự convert + biên dịch context binary) | NPU | Kiểm soát đầy đủ: lượng tử hoá, AR-N, chia graph → **nền cho Phần 3** | ❓ `qairt` không có bundle cho qcs8550 — phải thử tự biên dịch |
| **Genie** (Qualcomm, model từ AI Hub) | NPU | Đường "chính chủ" của Qualcomm | ❓ cần context binary cho v73 |
| **llama.cpp backend Hexagon** (upstream ggml-hexagon) | NPU | Mã mở, xem được kernel; bài "When NPUs…" dùng đường này | ❓ kiểm tra hỗ trợ Linux |
| **LiteRT** (TFLite, QNN delegate / NPU accelerator của Qualcomm) | NPU | Đường của Google; LiteRT-LM có recipe LLM | ❓ kiểm tra build cho Linux aarch64 |
| ONNX Runtime + QNN EP | NPU | Đường chuẩn công nghiệp (tuỳ chọn) | ❓ build cho Linux aarch64 |
| ExecuTorch + QNN backend | NPU | Đường của PyTorch/Meta (tuỳ chọn) | ❓ build cho Linux |
| MNN (QNN backend) / mllm (llm.npu) | NPU | Các framework nghiên cứu, có tối ưu NPU riêng | ❓ chủ yếu nhắm Android |
| llama.cpp CPU (`taskset -c 3,4,5`) | CPU | Đối chứng decode | ✅ 59,4 / 37,7 t/s |
| llama.cpp OpenCL (đã vá) | GPU | Đối chứng prefill | ✅ 710,8 / 28,6 t/s |
| MLC-LLM (OpenCL) | GPU | Đối chứng GPU thứ hai | ❓ |

**Bộ framework chính (bắt buộc): QAIRT/QNN trực tiếp · llama.cpp (backend Hexagon + GenieX
dùng plugin llama_cpp) · LiteRT** — ba hệ sinh thái khác nhau (Qualcomm, cộng đồng mã mở,
Google) cùng gọi xuống một HTP. Genie, ONNX Runtime, ExecuTorch, MNN/mllm là tuỳ chọn nếu dư
thời gian. Kèm đối chứng CPU + GPU.

Với mỗi SDK phải trích ra **"hồ sơ chuẩn bị model"**: kiểu lượng tử hoá trọng số/activation,
kích thước chunk prefill, graph tĩnh hay động, số graph, số lần dispatch mỗi token, op nào
chạy trên NPU/CPU, layout KV cache, có dùng chung trọng số prefill/decode không.

---

## 3. Phần 1 — Microbenchmark kiến trúc HTP

Viết bằng QNN (và Hexagon SDK nếu có) — độc lập với mọi framework LLM:

| Primitive | Đo cái gì | Liên quan |
|---|---|---|
| GEMM quét shape (M = 1…4096, K/N theo hidden size thật) | Peak thực tế theo INT8 / INT16 / FP16 / W4A16; điểm gãy theo M | Prefill vs decode |
| GEMV / M nhỏ | Băng thông DDR hiệu dụng khi M = 1–8 | Decode, speculative |
| Bộ nhớ on-chip (VTCM) | Dung lượng hữu dụng, điểm tràn | Kích thước tile, chunk |
| Độ trễ dispatch (FastRPC) | Chi phí cố định mỗi lần gọi NPU | Overhead mỗi token |
| Đổi graph / nạp context binary | Chi phí chuyển prefill ↔ decode | Chuyển pha |
| Op phi-GEMM: softmax, RMSNorm, RoPE, SiLU | Thông lượng so với GEMM | Attention, fallback |
| Attention theo độ dài context | Tỷ lệ attention vs FFN | Context dài |
| Truyền CPU ↔ NPU (shared buffer / copy) | Chi phí chuyển KV, activation | Lai CPU+NPU |

Kèm đo cùng primitive trên CPU (llama.cpp/ggml) và GPU (OpenCL) để có roofline cả 3 khối.

Mã: `4-Paper/ubench/`, đầu ra CSV.

---

## 4. Phần 2 — Mổ xẻ từng SDK

Với mỗi SDK × model × độ dài prompt/sinh:

- Đo end-to-end: TTFT, prefill t/s, decode t/s, RAM, năng lượng/token, chất lượng (perplexity).
- **Phân rã thời gian**: GEMM trên NPU / op phi-GEMM / fallback CPU / dispatch / đổi graph /
  copy dữ liệu (QNN profiling, log runtime, `perf`, trace FastRPC).
- Đối chiếu với roofline Phần 1: SDK đạt bao nhiêu % trần ở mỗi pha, và mất phần còn lại ở đâu.

Giả thuyết cần kiểm chứng:

| Hiện tượng | Giả thuyết kiến trúc |
|---|---|
| GenieX prefill 284 t/s, thua GPU 710 | Lượng tử hoá / chunk / số dispatch không khớp HTP; cần so với QNN trực tiếp để biết trần thật |
| Decode NPU (30,7) thua CPU (37,7) | Decode chặn bởi băng thông DDR; NPU không lợi băng thông, còn thêm dispatch mỗi token |
| Attention/softmax chậm trên NPU | Op phi-GEMM chạy trên đơn vị vector, không dùng khối ma trận |
| Fallback CPU tốn hơn chạy CPU thuần | Copy + đồng bộ cache + đổi layout |
| Chunk prefill cố định lãng phí | Padding tới AR-N; điểm gãy GEMM theo M |
| Chênh lệch giữa SDK tới 10× | Tổng hợp của các lựa chọn trên — phân rã được theo từng lựa chọn |

---

## 5. Phần 3 — Chuẩn bị model theo kiến trúc

Đóng góp: **mô hình chi phí** (tham số Phần 1) → **chọn tổ hợp lựa chọn** cho từng
(model × kịch bản), hiện thực bằng QNN trực tiếp, kiểm chứng.

| Pha | Lựa chọn |
|---|---|
| **Prefill** | Chunk / AR-N (32–512), độ dài context biên dịch, lượng tử hoá (W8A8, W4A16, W8A16, INT16 act), xử lý outlier, số phần chia graph, viết lại attention/softmax, prefill trên NPU vs GPU |
| **Decode** | W4 vs W8, lượng tử hoá KV cache, layout KV, dùng chung trọng số prefill/decode, gộp nhiều bước để giảm dispatch, speculative decoding (dùng compute NPU rảnh), **decode trên CPU/GPU thay NPU** |
| **Chuyển pha** | Chi phí đổi graph, chuyển KV giữa khối, điểm cắt theo độ dài prompt / sinh |
| **Kịch bản** | Chat (prompt ngắn, sinh dài), RAG/tóm tắt (prompt dài, sinh ngắn), agent (nhiều lượt) |

Kiểm chứng:
- So với **từng SDK** ở cấu hình mặc định.
- So với **vét cạn** không gian lựa chọn: khoảng cách tới tối ưu, thứ hạng dự đoán vs thực tế.
- **Model held-out**: dựng mô hình trên một nhóm model, kiểm chứng trên model chưa thấy.
- Luôn báo chất lượng (perplexity + 1–2 benchmark nhỏ) song song với tốc độ.

Model: Qwen3 0.6B / 1.7B / 4B, Llama-3.2 1B / 3B, Phi-mini, (8B nếu RAM 14 GiB cho phép).

---

## 6. Rủi ro & cách giảm

| Rủi ro | Mức | Cách giảm |
|---|---|---|
| Không tự biên dịch được QNN context binary cho HTP v73 | **Cao** | Thử ngay tuần 1–2. Nếu thất bại: Phần 3 dùng llama.cpp-Hexagon (mã mở, sửa được kernel/cấu hình) làm nền |
| Framework không build được trên Linux/QCS8550 | **Cao** | Tuần 1–3 chỉ làm "có chạy được không" cho QAIRT, llama.cpp-Hexagon, LiteRT; thiếu cái nào thì lấy framework tuỳ chọn thay |
| Model không giống hệt nhau giữa SDK (quant, tokenizer) | Trung bình | Cùng checkpoint gốc, ghi rõ quant; báo chất lượng để so công bằng |
| Trùng với "Is Your NPU Ready for LLMs?" | Trung bình | Đọc kỹ tuần 1; nhấn mạnh phân rã theo kiến trúc + đề xuất + kiểm chứng |
| Đo năng lượng | Trung bình | Power meter ở nguồn board, trừ idle |
| Chỉ một chip, đời cũ (v73) | Thấp–TB | Phương pháp mang sang chip khác được; nếu dư thời gian thêm 1 thiết bị Snapdragon đời mới |
| License SDK cấm công bố benchmark | Thấp–TB | Đọc license tuần 1 |

---

## 7. Lộ trình công bố

### 7.1 Bậc thang venue

| Bậc | Venue | Deadline (đã tra 2026-12-05) | Nộp gì |
|---|---|---|---|
| **1** | **Workshop của MobiSys 2027** (vd. EMDL hoặc workshop on-device AI tương tự) — hội nghị tổ chức **21–25/6/2027 tại TP. Hồ Chí Minh** | Chưa công bố; workshop MobiSys thường ~ tháng 3 → **giả định 15/3/2027** | Bản 4–6 trang: Phần 1 + 2 |
| 1' | arXiv | Ngay sau khi nộp workshop (nếu workshop cho phép) | Cùng bản workshop, để có dấu mốc |
| **2** | **IISWC 2027** | Tracker ước lượng **~22/5/2027** (chưa có CFP chính thức) | Bản đầy đủ: cả 3 phần |
| 3 | SoICT 2027 / IEEE Embedded Systems Letters / ACM TECS | ~ T6–T8/2027 / rolling | Phương án dự phòng nếu bậc 2 bị từ chối: sửa theo review rồi nộp |
| — | MobiSys 2027 chính | 4/12/2026 — **đã qua** | — |

Lý do chọn workshop MobiSys: đúng chủ đề (AI trên thiết bị), hội nghị diễn ra ở Việt Nam
(dễ đi trình bày, gặp cộng đồng), deadline vừa sức với 3 tháng.

### 7.2 Timeline (bắt đầu tuần 7/12/2026)

| Tuần | Ngày | Việc | Cổng quyết định |
|---|---|---|---|
| 1–3 | 7/12 – 27/12 | Đọc kỹ related work; thử QAIRT tự biên dịch cho v73; thử llama.cpp-Hexagon, LiteRT trên board; mua power meter | **Cổng 1 (27/12):** ≥ 3 đường NPU chạy được? Nếu không → thay bằng framework dự phòng hoặc thu hẹp |
| 4–6 | 28/12 – 17/1 | Phần 1: microbenchmark HTP + CPU + GPU; dựng pipeline đo tự động → CSV | |
| 7–9 | 18/1 – 7/2 | Phần 2: chạy LLM trên từng framework, phân rã thời gian, đo năng lượng; **viết ra danh sách phát hiện** | **Cổng 2 (7/2):** có ≥ 4–5 phát hiện không hiển nhiên, có giải thích kiến trúc? Nếu không → đào sâu thêm, chưa viết |
| 10–11 | 8/2 – 21/2 | Viết bản nháp workshop (hình trước, chữ sau) | |
| 12 | 22/2 – 28/2 | Review nội bộ vòng 1 (thầy / người đã có bài ở venue systems) | |
| 13 | 1/3 – 7/3 | Sửa, sửa tiếng Anh, kiểm tra ẩn danh, chuẩn bị artifact | |
| 14 | 8/3 – 15/3 | **Nộp workshop** + arXiv | 🎯 |
| 15–20 | 16/3 – 26/4 | Phần 3: mô hình chi phí, hiện thực bằng QAIRT, vét cạn, held-out | **Cổng 3 (26/4):** cách chuẩn bị đề xuất có thắng framework mặc định rõ ràng không? Nếu không → IISWC nộp dạng characterization (Phần 1+2 mở rộng) |
| 21–23 | 27/4 – 17/5 | Viết bản đầy đủ, review nội bộ vòng 2 | |
| 24 | 18/5 – 22/5 | **Nộp IISWC** | 🎯 |
| — | T6/2027 | Trình bày workshop tại MobiSys (TP.HCM) nếu được nhận | |

### 7.3 Reviewer sẽ chấm gì — checklist trước khi nộp

- [ ] **Câu khác biệt** rõ trong Introduction: khác "Is Your NPU Ready for LLMs?" và "When NPUs
      Are Not Always Faster" ở đâu (phân rã theo kiến trúc, Linux edge, đề xuất + kiểm chứng)
- [ ] **4–6 phát hiện đánh số** (Finding 1…N), mỗi cái có số liệu + giải thích kiến trúc
- [ ] **Phân tích nguyên nhân**, không chỉ bảng t/s: phân rã thời gian, roofline, profiler
- [ ] **Công bằng giữa framework**: cùng checkpoint gốc, ghi rõ lượng tử hoá, báo chất lượng
      (perplexity) song song tốc độ
- [ ] **Thống kê**: ≥ 5 lần lặp, mean ± std, có warm-up, ghi tần số/governor/nhiệt độ
- [ ] **Năng lượng** đo bằng power meter, trừ idle
- [ ] **Bài học thực hành** cho người triển khai (vd. khi nào nên decode trên CPU)
- [ ] **Tái lập được**: phiên bản phần mềm, script, CSV, artifact ẩn danh
- [ ] **Giới hạn** nói thẳng: một chip, đời v73, framework đóng
- [ ] Đúng template, số trang, ẩn danh (không IP, không tên người, không link repo thật)

### 7.4 Cách viết

1. Tuần 9: viết **danh sách phát hiện + 1 câu đóng góp** trước — chưa có thì chưa viết bài.
2. Vẽ **hình trước**, mỗi phát hiện một hình; dựng bài quanh hình.
3. Abstract và Introduction viết lại nhiều lần, cuối cùng mới chốt.
4. Viết thẳng bằng tiếng Anh trên Overleaf, template của venue.
5. Ít nhất một người đồng tác giả / người góp ý **đã có bài ở venue systems** đọc trước khi nộp.

---

## 8. Lưu ý chung

- **Tái lập được**: ghi phiên bản từng SDK, QAIRT, driver, kernel, governor; mọi hình sinh từ CSV.
- **Double-blind**: tạo bản artifact ẩn danh; repo hiện có IP board và ghi chú cá nhân.
- **An toàn khi đo**: luôn giới hạn core CPU (`taskset` / `--cpuset-cpus`) — chạy CPU không
  giới hạn làm sập board (xem [2-Deploy/CPU.md](../2-Deploy/CPU.md)).
- Gửi bản vá OpenCL zero-free-mem lên llama.cpp upstream.

---

## 9. Việc cần làm tuần này

- [ ] Đọc kỹ "Is Your NPU Ready for LLMs?" và "When NPUs Are Not Always Faster"
- [ ] Thử convert + biên dịch Qwen3-0.6B bằng QNN SDK thành context binary cho HTP v73
- [ ] Thử build/chạy trên board: llama.cpp backend Hexagon, LiteRT (QNN delegate / LiteRT-LM)
- [ ] Kiểm tra QNN profiling / Hexagon SDK sysMonApp chạy được trên board
- [ ] Mua power meter
- [ ] Đọc license benchmark của các SDK; theo dõi CFP các workshop MobiSys 2027 và IISWC 2027
- [ ] Chốt đồng tác giả / người hướng dẫn
