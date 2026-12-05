# Kế hoạch viết & nộp paper: NPU cho LLM on-device trên QCS8550

> Bản nháp kế hoạch, lập ngày 2026-12-05. Mọi deadline hội nghị ghi bên dưới là **ước
> lượng theo chu kỳ các năm trước** — phải kiểm tra lại trên trang CFP chính thức trước
> khi chốt.

---

## 1. Câu chuyện của paper (một câu)

> **"NPU có thật sự là lựa chọn tốt nhất để chạy LLM on-device không?"** — Đo đạc có hệ
> thống CPU / GPU / NPU trên một SoC Qualcomm (QCS8550, Hexagon HTP v73, Adreno 740)
> chạy Linux, cho thấy NPU **không** thắng tuyệt đối: GPU thắng prefill (2,5×), CPU
> 3 core lớn thắng decode (+23%), NPU chỉ thắng ở hiệu quả năng lượng/độ ổn định (cần
> chứng minh).

Đây là góc nhìn phản biện lại xu hướng "NPU everywhere" (AI PC, Copilot+ PC, Snapdragon
X, Intel Lunar Lake, AMD XDNA, Apple ANE…) — đúng chất **"NPU trending"** nhưng có số liệu
thật, không chỉ là survey.

### Tiêu đề tạm

- *Is the NPU Worth It? Characterizing On-Device LLM Inference Across CPU, GPU and NPU on
  a Qualcomm Edge SoC*
- *Beyond the NPU Hype: An Empirical Study of Heterogeneous LLM Inference on Snapdragon-Class
  Edge Hardware*

---

## 2. Đóng góp (contributions) — dựa trên những gì repo đã có

| # | Đóng góp | Đã có trong repo | Còn thiếu |
|---|---|---|---|
| C1 | **Đặc tả hiệu năng** CPU/GPU/NPU cho LLM trên cùng 1 SoC | Qwen3-0.6B, Llama-3.2-1B (GPU) | Nhiều model, nhiều quant, context dài, **năng lượng**, nhiệt |
| C2 | **Phát hiện về CPU dị thể**: thêm core nhỏ làm decode **chậm đi** (straggler), CPU không giới hạn core làm sập board | [CPU.md](../2-Deploy/CPU.md) | Lặp lại có thống kê, giải thích bằng perf counter |
| C3 | **Bug upstream llama.cpp** (VRAM = 1 GiB margin → chia 0 → NaN → OOB) + bản vá | [patch](../2-Deploy/llama-cpp-opencl-zero-free-mem.patch) | **Gửi PR upstream** để có link trích dẫn |
| C4 | **Bài học triển khai** NPU trên Linux-on-Android-kernel: glibc, runc, affinity guard, fallback âm thầm về CPU | [nhat-ky-su-co.md](../3-Test/nhat-ky-su-co.md) (11 lỗi) | Hệ thống hoá thành taxonomy |
| C5 | **Hướng dẫn chọn backend** theo workload (RAG vs chat vs agent) | Bảng chọn trong 2-Deploy | Mô hình hoá: TTFT + decode × độ dài → chọn backend tối ưu |

C1 + C2 + C5 là lõi "research". C3 + C4 làm paper có giá trị "experience/practice"
(rất hợp các workshop systems).

---

## 3. Điểm yếu hiện tại — reviewer sẽ bắt ngay

1. **So sánh không cùng stack phần mềm**: NPU chạy qua GenieX (plugin llama_cpp + HTP),
   GPU qua llama.cpp tự build, CPU qua llama-bench. → Phải thêm ít nhất một cấu hình
   **cùng framework** (llama.cpp upstream có backend Hexagon/HTP; hoặc QNN/Genie với
   context binary export từ Qualcomm AI Hub) để tách "phần cứng" khỏi "phần mềm".
2. **Chỉ 1–2 model nhỏ (0,6B–1B)**. Cần quét tới 3B–8B để thấy điểm NPU bắt đầu thắng
   (memory-bound vs compute-bound).
3. **Không có số năng lượng** — trong khi luận điểm chính của NPU là perf/W. **Đây là
   thiếu sót lớn nhất.**
4. NPU chưa có độ lệch chuẩn, chưa lặp nhiều lần.
5. Chưa đo **chất lượng** (perplexity/accuracy) — quant khác nhau giữa backend có thể làm
   sai lệch so sánh.
6. Chỉ 1 thiết bị → nên có thêm ít nhất 1 điểm so sánh (vd. Snapdragon 8 Gen 3 / X Elite,
   Jetson Orin Nano, hoặc Raspberry Pi 5 + Hailo) nếu có.

---

## 4. Ma trận thực nghiệm cần chạy

| Trục | Giá trị |
|---|---|
| Model | Qwen3-0.6B, Llama-3.2-1B, Qwen3-1.7B, Llama-3.2-3B, Phi-3.5-mini (3.8B), Qwen3-4B, (Llama-3.1-8B nếu RAM cho phép) |
| Quant | Q4_0, Q8_0, (W4A16/W8A16 cho QNN) |
| Backend | CPU (`3,4,5` / `0,1,2` / `2,3,4,5`), GPU OpenCL, NPU GenieX, NPU llama.cpp-Hexagon, `hybrid` |
| Prompt len | 128, 512, 1024, 2048, 4096 |
| Gen len | 32, 128, 512 |
| Batch / concurrency (server) | 1, 2, 4 request song song |
| Lặp | ≥ 5 lần, báo mean ± std, warm-up bỏ lần đầu |

**Metric:** prefill t/s, decode t/s, **TTFT**, end-to-end latency, peak RAM, **công suất
(W) và năng lượng/token (mJ/token)**, nhiệt độ SoC + throttling theo thời gian (chạy 10–30
phút liên tục), perplexity (WikiText-2) để kiểm tra chất lượng.

**Đo năng lượng:** USB/DC power meter ở nguồn board (vd. Monsoon, Otii, hoặc INA219/INA226
giá rẻ), trừ công suất idle. Đọc thêm `/sys/class/power_supply`, `/sys/class/thermal`
nếu có. Ghi log đồng bộ timestamp với benchmark.

**Tự động hoá:** viết `4-Paper/bench/run_matrix.sh` → xuất CSV; `4-Paper/bench/plot.py` →
hình cho paper. Mọi số trong paper phải sinh lại được từ CSV (artifact evaluation).

⚠️ An toàn: luôn giới hạn core (`taskset` / `--cpuset-cpus`) như repo đã ghi — một lần sập
board giữa đêm là mất cả đêm đo.

---

## 5. Cấu trúc paper (6 trang workshop / 10–12 trang full)

1. **Introduction** — xu hướng NPU (AI PC, smartphone, edge), câu hỏi nghiên cứu, đóng góp.
2. **Background** — kiến trúc QCS8550 (Kryo dị thể, Adreno 740, Hexagon HTP v73), prefill
   vs decode (compute- vs memory-bound), stack phần mềm (QNN/QAIRT, Genie, GenieX,
   llama.cpp OpenCL/Hexagon).
3. **Methodology** — phần cứng, phần mềm, model, cách đo, cách đảm bảo backend thật sự
   được dùng (log `HTP0`, cột `backend`) — đây là điểm hay, nhiều paper khác bỏ qua.
4. **Results**
   - 4.1 Throughput theo backend × model size × prompt length
   - 4.2 Năng lượng & perf/W
   - 4.3 Nhiệt & hiệu năng duy trì
   - 4.4 CPU dị thể: hiệu ứng straggler
   - 4.5 Chất lượng (perplexity) theo backend/quant
5. **Deployment lessons** — taxonomy 11 lỗi, fallback âm thầm, bug OpenCL VRAM ≤ 1 GiB.
6. **Discussion** — khi nào nên dùng NPU; gợi ý cho framework (scheduling prefill→GPU,
   decode→CPU/NPU; heterogeneous split).
7. **Related work** — xem mục 6.
8. **Conclusion** + link repo/artifact.

---

## 6. Related work cần đọc & trích dẫn (kiểm tra lại tên/năm khi viết)

- **llm.npu / mllm-NPU** — Xu et al., "Fast On-device LLM Inference with NPUs" (ASPLOS 2025)
- **HeteroLLM** — suy luận LLM dị thể CPU/GPU/NPU trên SoC di động (2025)
- **PowerInfer-2** — LLM nhanh trên smartphone (2024)
- **MELTing point** — Laskaridis et al., benchmark LLM trên thiết bị di động (MobiCom 2024)
- **"LLMs on Mobile Devices: Measurements, Analysis, and Insights"** (EdgeFM 2024)
- **MLC-LLM**, **llama.cpp**, **ExecuTorch**, **Qualcomm AI Hub / Genie**
- Survey NPU: Apple ANE, Intel NPU (Meteor/Lunar Lake), AMD XDNA, MediaTek APU, Google
  Edge TPU; MLPerf Mobile / MLPerf Client
- Các survey "on-device LLM" 2024–2026

Việc đầu tiên: tìm 2–3 paper gần nhất (2025–2026) đã đo QCS8550 / Snapdragon 8 Gen 2
để định vị khác biệt (Linux + container + nhiều backend + năng lượng).

---

## 7. Chọn venue

Chiến lược 2 bước: **workshop/arXiv trước để có dấu mốc → bản mở rộng nộp hội nghị/tạp chí**.

| Ưu tiên | Venue | Loại | Deadline thường rơi vào | Độ hợp |
|---|---|---|---|---|
| 0 | **arXiv** | preprint | bất kỳ lúc nào | Đăng ngay khi có bản workshop |
| 1 | **EdgeSys** (workshop @ EuroSys) | workshop 6 trang | ~ tháng 1–2 | Rất hợp, chấp nhận experience paper |
| 1 | **EMDL** (workshop @ MobiSys) | workshop | ~ tháng 3–4 | Rất hợp (DL trên mobile) |
| 2 | **IISWC** (IEEE Int'l Symp. on Workload Characterization) | hội nghị | ~ tháng 4–5 | **Hợp nhất** với paper đặc tả workload |
| 2 | **SenSys / MobiCom** | hội nghị top | ~ tháng 3–4 / tháng 3 & 8 | Khó, cần thêm đóng góp hệ thống (vd. scheduler) |
| 2 | **ISPASS** | hội nghị | ~ tháng 10–11 | Hợp (phân tích hiệu năng) |
| 3 | **SoICT / KSE / RIVF / ATC** (VN) | hội nghị | ~ tháng 6–8 | An toàn, nhanh, phù hợp nếu cần công bố sớm |
| 3 | **IEEE Embedded Systems Letters**, **ACM TECS**, **IEEE Access** | tạp chí | rolling | Bản mở rộng có năng lượng + nhiều thiết bị |

**Đề xuất:** EdgeSys 2027 hoặc EMDL 2027 (tuỳ deadline thật) → arXiv → mở rộng nộp
**IISWC 2027**. Nếu cần chắc chắn có bài trong năm: song song chuẩn bị một bản cho
SoICT 2027.

---

## 8. Timeline (giả định bắt đầu tuần 2026-12-07, nhắm workshop deadline ~ cuối tháng 2/2027)

| Tuần | Việc | Sản phẩm |
|---|---|---|
| T1 (07–13/12) | Chốt venue + đọc CFP; đọc 10–15 paper related work; **gửi PR bản vá OpenCL lên llama.cpp** | Danh sách venue + deadline thật, bảng related work, link PR |
| T2 (14–20/12) | Viết script `run_matrix.sh`, `plot.py`; tải đủ model; dựng llama.cpp-Hexagon để có NPU cùng stack | Pipeline đo tự động → CSV |
| T3 (21–27/12) | Mua/lắp power meter, đo idle, kiểm chứng phép đo | Quy trình đo năng lượng |
| T4–T5 (28/12–10/1) | **Chạy toàn bộ ma trận** (chạy đêm), lặp ≥5 lần | CSV đầy đủ |
| T6 (11–17/1) | Đo nhiệt/throttling dài hạn, perplexity, concurrency server | CSV bổ sung |
| T7 (18–24/1) | Phân tích, vẽ hình, chốt 3–4 phát hiện chính | Bộ hình + bảng |
| T8–T9 (25/1–7/2) | Viết bản nháp đầy đủ (LaTeX, template đúng venue) | Draft v1 |
| T10 (8–14/2) | Review nội bộ (thầy hướng dẫn / đồng nghiệp), sửa | Draft v2 |
| T11 (15–21/2) | Đánh bóng, kiểm tra ẩn danh (double-blind!), chuẩn bị artifact | Bản nộp |
| T12 | **Nộp** + đăng arXiv (nếu venue cho phép) | 🎯 |

Sau khi nộp workshop: mở rộng (thêm thiết bị thứ 2, đề xuất scheduler prefill/decode dị
thể) để nộp IISWC.

---

## 9. Lưu ý quan trọng

- **Double-blind:** repo hiện có IP board, tên người, ghi chú tiếng Việt → khi nộp phải
  tạo bản artifact ẩn danh (vd. anonymous.4open.science), xoá IP/hostname.
- **Bản quyền/NDA:** kiểm tra GenieX/QAIRT có điều khoản nào hạn chế công bố benchmark
  không (một số SDK cấm publish số đo nếu chưa xin phép).
- **Viết bằng tiếng Anh**; dùng Overleaf + template ACM/IEEE đúng venue.
- **Tái lập được:** ghi đủ commit llama.cpp (`e1a1abb`), GenieX v0.3.17, QAIRT
  v2.45.0.260326, kernel, tần số CPU, governor.
- Phân công tác giả, thứ tự tên, người liên hệ — chốt từ tuần 1.

---

## 10. Việc cần làm ngay tuần này

- [ ] Xác nhận deadline thật của EdgeSys 2027, EMDL 2027, IISWC 2027, SoICT 2027
- [ ] Gửi PR bản vá `llama-cpp-opencl-zero-free-mem.patch` lên llama.cpp upstream
- [ ] Đọc llm.npu (ASPLOS'25), HeteroLLM, MELTing point — ghi chú khác biệt với mình
- [ ] Kiểm tra điều khoản công bố benchmark của GenieX/QAIRT
- [ ] Đặt mua power meter
- [ ] Tạo Overleaf project + khung 8 mục ở trên
