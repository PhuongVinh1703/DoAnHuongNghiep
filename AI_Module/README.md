# AI Module v4.0 — Reserve & Relish (Phát hiện gian lận POS)

## 1. Cấu trúc tệp
- `GenerateTrainingData.py`: Sinh tập dữ liệu huấn luyện 12.100 mẫu (7.000 bình thường gồm 18% vùng xám hợp lệ + 5.100 bất thường gồm 30% gian lận tinh vi).
- `train_model.py`: Huấn luyện mô hình Random Forest 2 tầng (`binary_model.pkl`, `multi_model.pkl`) không rò rỉ dữ liệu (`StandardScaler` chỉ fit trên tập Train và từng fold CV), hỗ trợ trọng số x5 (`sample_weight`) và so sánh đối chứng với Baseline 6 Luật thép.
- `predict_api.py`: Dịch vụ REST API (Flask / Gunicorn) hỗ trợ `/health`, `/predict`, `/feedback`, `/retrain`, `/retrain/status`. Tự động huấn luyện lại nếu chưa có tệp `.pkl`.
- `training_data.csv`: Dữ liệu huấn luyện v4.0 đã sinh sẵn (12.100 mẫu).
- `model_config.json`: Thông số mô hình và kết quả đánh giá mới nhất.
- `requirements.txt`: Danh sách thư viện Python cần cài đặt.
- `install_and_run.bat`: Script tự động cài đặt, huấn luyện và chạy API trên Windows.

## 2. Hướng dẫn chạy trên máy cá nhân (Windows)
1. Giải nén thư mục `AI_Module/` đè vào thư mục `AI_Module/` trong repo của bạn (nhớ xóa 2 tệp cũ `feedback_data.jsonl` và `anomaly_model.pkl` nếu còn).
2. Chạy tệp `install_and_run.bat` (hoặc chạy lần lượt):
   ```bash
   pip install -r requirements.txt
   python train_model.py
   python predict_api.py
   ```
   *(Lưu ý: Không đóng gói sẵn tệp `.pkl` trong file nén để tránh lệch phiên bản `scikit-learn` giữa các máy. Chỉ cần chạy `python train_model.py` hoặc khởi động `predict_api.py` là hệ thống tự sinh `.pkl` chuẩn theo đúng phiên bản Python/scikit-learn trên máy bạn trong ~3 giây.)*

## 3. Lệnh triển khai trên Render
- **Root Directory:** `AI_Module`
- **Build Command:** `pip install -r requirements.txt && python train_model.py`
- **Start Command:** `gunicorn predict_api:app --bind 0.0.0.0:$PORT`
