"""
predict_api.py (v4.0)
Dịch vụ REST API (Flask + Gunicorn) tích hợp với ứng dụng di động Flutter:
  - GET  /health         : Kiểm tra trạng thái dịch vụ và thông số mô hình
  - POST /predict        : Chấm điểm rủi ro giao dịch bằng Random Forest 2 tầng + Hybrid Rules
  - POST /feedback       : Ghi nhận nhãn xác nhận Đúng/Sai từ Quản lý (trọng số x5)
  - POST /retrain        : Gộp feedback_data.csv vào training_data.csv và huấn luyện lại nền
  - GET  /retrain/status : Theo dõi tiến độ huấn luyện lại
"""

import csv
import os
import pickle
import subprocess
import sys
import threading
import pandas as pd
from flask import Flask, jsonify, request

app = Flask(__name__)

BASE_DIR = os.path.dirname(os.path.abspath(__file__))

# ── Cấu hình ngưỡng nghiệp vụ (đồng bộ với Mobile App) ─────────
UNUSUAL_HOURS                = set(list(range(0, 8)) + [23])  # 0h-7h và 23h
EXTREME_NIGHT_HOURS          = {1, 2, 3, 4}                   # Nửa đêm tuyệt đối bất thường
EXCESSIVE_DISCOUNT_THRESHOLD = 25.0                           # Giảm giá >= 25% (mềm)
EXTREME_DISCOUNT_THRESHOLD   = 50.0                           # Giảm giá >= 50% (cứng)
SPEED_ANOMALY_SEC            = 120.0                          # Phiên < 120s (mềm khi >= 3 món)
EXTREME_SPEED_SEC            = 45.0                           # Phiên < 45s với >= 3 món (cứng)
FREQUENT_VOID_MIN            = 5                              # Số lần hủy món >= 5
FREQUENT_CANCEL_RATE_MIN     = 0.50                           # Tỷ lệ hủy >= 50%
ADD_REMOVE_RATIO_MIN         = 0.70                           # Tỷ lệ thêm/xóa >= 70%
SOFT_RULE_AI_GATE            = 0.45                           # Ngưỡng AI cho phép học từ Feedback
FEEDBACK_SAMPLE_WEIGHT       = 5.0                            # Nhân trọng số x5 cho mẫu phản hồi thực tế

# 9 đặc trưng đầu vào — đúng thứ tự huấn luyện
FEATURES = [
    "session_duration",
    "num_items_ordered",
    "cancel_rate",
    "transaction_hour",
    "checkout_time_sec",
    "void_count",
    "discount_percent",
    "add_remove_ratio",
    "items_removed_after_confirm",
]

# Ánh xạ tên tiếng Anh -> tiếng Việt
ANOMALY_TYPE_VN = {
    "CancelAfterPayment":   "Hủy món sau xác nhận",
    "ExcessiveDiscount":    "Lạm dụng giảm giá",
    "SpeedAnomaly":         "Thanh toán siêu tốc",
    "UnusualHours":         "Giao dịch ngoài giờ",
    "FrequentCancellation": "Hủy bill liên tục",
    "AddRemoveAnomaly":     "Thêm/xóa món bất thường",
    "Normal":               "Bình thường",
}

REQUIRED_ARTIFACTS = [
    "binary_model.pkl",
    "multi_model.pkl",
    "scaler.pkl",
    "label_encoder.pkl",
]

# ── Load Models (Thread-safe + Tự huấn luyện nếu chưa có .pkl) ──
_model_lock   = threading.RLock()
binary_model  = None
multi_model   = None
scaler        = None
label_encoder = None


def ensure_models_exist():
    """Nếu chưa có file .pkl (ví dụ khi mới tải về hoặc deploy lên Render), tự chạy huấn luyện."""
    missing = [f for f in REQUIRED_ARTIFACTS if not os.path.exists(os.path.join(BASE_DIR, f))]
    if not missing:
        return
    print(f"Chưa thấy file model ({missing}). Đang tự động khởi tạo model khớp phiên bản scikit-learn...")
    training_csv = os.path.join(BASE_DIR, "training_data.csv")
    if not os.path.exists(training_csv):
        subprocess.run([sys.executable, os.path.join(BASE_DIR, "GenerateTrainingData.py")], cwd=BASE_DIR, check=True)
    subprocess.run([sys.executable, os.path.join(BASE_DIR, "train_model.py")], cwd=BASE_DIR, check=True)


def load_models() -> bool:
    global binary_model, multi_model, scaler, label_encoder
    try:
        ensure_models_exist()
        with open(os.path.join(BASE_DIR, "binary_model.pkl"), "rb") as f:
            new_bin = pickle.load(f)
        with open(os.path.join(BASE_DIR, "multi_model.pkl"), "rb") as f:
            new_multi = pickle.load(f)
        with open(os.path.join(BASE_DIR, "scaler.pkl"), "rb") as f:
            new_scaler = pickle.load(f)
        with open(os.path.join(BASE_DIR, "label_encoder.pkl"), "rb") as f:
            new_le = pickle.load(f)

        with _model_lock:
            binary_model = new_bin
            multi_model = new_multi
            scaler = new_scaler
            label_encoder = new_le

        print(f"Models v4.0 đã load xong ({getattr(binary_model, 'n_estimators', '?')} trees)")
        return True
    except Exception as ex:
        print(f"Lỗi load model: {ex}")
        return False


if not load_models():
    print("Hãy chạy GenerateTrainingData.py và train_model.py trước!")
    sys.exit(1)


# ── GET /health ────────────────────────────────────────────────
@app.route("/health", methods=["GET"])
def health():
    with _model_lock:
        classes = list(label_encoder.classes_) if label_encoder else []
    return jsonify({
        "status":                       "ok",
        "model_version":                "4.0",
        "features":                     FEATURES,
        "anomaly_types":                classes,
        "unusual_hours":                sorted(list(UNUSUAL_HOURS)),
        "excessive_discount_threshold": EXCESSIVE_DISCOUNT_THRESHOLD,
        "feedback_weight":              FEEDBACK_SAMPLE_WEIGHT,
    })


# ── POST /predict ──────────────────────────────────────────────
@app.route("/predict", methods=["POST"])
def predict():
    try:
        data = request.get_json(silent=True)
        if not data:
            return jsonify({"status": "error", "message": "Body rỗng"}), 400

        session_duration            = float(data.get("session_duration",            0))
        num_items_ordered           = float(data.get("num_items_ordered",           1))
        cancel_rate                 = float(data.get("cancel_rate",                 0))
        tx_hour                     = float(data.get("transaction_hour",           12))
        checkout_time_sec           = float(data.get("checkout_time_sec",         300))
        void_count                  = float(data.get("void_count",                  0))
        discount_pct                = float(data.get("discount_percent",            0))
        add_remove_ratio            = float(data.get("add_remove_ratio",            0))
        items_removed_after_confirm = float(data.get("items_removed_after_confirm", 0))

        # Dùng DataFrame có tên cột để khớp tuyệt đối với StandardScaler (không sinh warning)
        fv_df = pd.DataFrame([{
            "session_duration":            session_duration,
            "num_items_ordered":           num_items_ordered,
            "cancel_rate":                 cancel_rate,
            "transaction_hour":            tx_hour,
            "checkout_time_sec":           checkout_time_sec,
            "void_count":                  void_count,
            "discount_percent":            discount_pct,
            "add_remove_ratio":            add_remove_ratio,
            "items_removed_after_confirm": items_removed_after_confirm,
        }], columns=FEATURES)

        with _model_lock:
            X_scaled = scaler.transform(fv_df)
            proba = float(binary_model.predict_proba(X_scaled)[0][1])
            is_anomaly = proba >= 0.50

            anomalies = []
            multi_proba = None
            if is_anomaly and hasattr(multi_model, "predict_proba"):
                multi_proba = multi_model.predict_proba(X_scaled)[0]
                for idx, p in enumerate(multi_proba):
                    if p > 0.25:
                        anomaly_type = label_encoder.inverse_transform([idx])[0]
                        anomalies.append({
                            "type":    anomaly_type,
                            "type_vn": ANOMALY_TYPE_VN.get(anomaly_type, anomaly_type),
                            "score":   round(float(p), 4),
                            "source":  "ai",
                        })

            if not anomalies and is_anomaly:
                type_idx = int(multi_model.predict(X_scaled)[0])
                anomaly_type = label_encoder.inverse_transform([type_idx])[0]
                score_val = float(multi_proba[type_idx]) if multi_proba is not None else proba
                anomalies.append({
                    "type":    anomaly_type,
                    "type_vn": ANOMALY_TYPE_VN.get(anomaly_type, anomaly_type),
                    "score":   round(score_val, 4),
                    "source":  "ai",
                })

        # ── Hybrid Rules: Tách Luật Cứng (không khoan nhượng) & Luật Mềm (tôn trọng Feedback) ──
        rules_triggered = []

        def upsert_rule_anomaly(anom_type: str, rule_score: float, src: str = "rule"):
            for existing in anomalies:
                if existing["type"] == anom_type:
                    existing["score"] = round(max(existing["score"], rule_score), 4)
                    existing["source"] = "hybrid"
                    return
            anomalies.append({
                "type":    anom_type,
                "type_vn": ANOMALY_TYPE_VN.get(anom_type, anomaly_type),
                "score":   round(rule_score, 4),
                "source":  src,
            })

        # 1. CancelAfterPayment (Luật cứng tuyệt đối: xóa món sau khi đã gửi bếp)
        if items_removed_after_confirm > 0:
            is_anomaly = True
            rules_triggered.append("CancelAfterPayment")
            rule_score = min(0.99, 0.92 + 0.02 * min(items_removed_after_confirm, 3))
            upsert_rule_anomaly("CancelAfterPayment", rule_score, "rule")

        # 2. SpeedAnomaly (Cứng nếu <45s & >=3 món; Mềm nếu <120s & >=3 món và AI đồng thuận)
        if 0 < session_duration < EXTREME_SPEED_SEC and num_items_ordered >= 3:
            is_anomaly = True
            rules_triggered.append("SpeedAnomaly")
            upsert_rule_anomaly("SpeedAnomaly", 0.95, "rule")
        elif 0 < session_duration < SPEED_ANOMALY_SEC and num_items_ordered >= 3 and proba >= SOFT_RULE_AI_GATE:
            is_anomaly = True
            rules_triggered.append("SpeedAnomaly")
            upsert_rule_anomaly("SpeedAnomaly", max(0.82, proba), "hybrid")

        # 3. ExcessiveDiscount (Cứng nếu >=50%; Mềm nếu >=25% và AI đồng thuận — học được VIP qua Feedback)
        if discount_pct >= EXTREME_DISCOUNT_THRESHOLD:
            is_anomaly = True
            rules_triggered.append("ExcessiveDiscount")
            rule_score = min(0.99, round(0.90 + (discount_pct - 50.0) / 500.0, 4))
            upsert_rule_anomaly("ExcessiveDiscount", rule_score, "rule")
        elif discount_pct >= EXCESSIVE_DISCOUNT_THRESHOLD and proba >= SOFT_RULE_AI_GATE:
            is_anomaly = True
            rules_triggered.append("ExcessiveDiscount")
            rule_score = min(0.95, round(0.80 + (discount_pct - 25.0) / 250.0, 4))
            upsert_rule_anomaly("ExcessiveDiscount", max(rule_score, proba), "hybrid")

        # 4. UnusualHours (Cứng vào 1h-4h sáng; Mềm vào 0h, 5h-7h, 23h khi AI đồng thuận)
        hour_int = int(tx_hour)
        if hour_int in EXTREME_NIGHT_HOURS:
            is_anomaly = True
            rules_triggered.append("UnusualHours")
            upsert_rule_anomaly("UnusualHours", 0.92, "rule")
        elif hour_int in UNUSUAL_HOURS and proba >= SOFT_RULE_AI_GATE:
            is_anomaly = True
            rules_triggered.append("UnusualHours")
            upsert_rule_anomaly("UnusualHours", max(0.78, proba), "hybrid")

        # 5. FrequentCancellation (Cứng nếu >=8 void & >=70%; Mềm nếu >=5 void & >=50% và AI đồng thuận)
        if void_count >= 8 and cancel_rate >= 0.70:
            is_anomaly = True
            rules_triggered.append("FrequentCancellation")
            upsert_rule_anomaly("FrequentCancellation", 0.93, "rule")
        elif void_count >= FREQUENT_VOID_MIN and cancel_rate >= FREQUENT_CANCEL_RATE_MIN and proba >= SOFT_RULE_AI_GATE:
            is_anomaly = True
            rules_triggered.append("FrequentCancellation")
            upsert_rule_anomaly("FrequentCancellation", max(0.86, proba), "hybrid")

        # 6. AddRemoveAnomaly (Cứng nếu >=85%; Mềm nếu >=70% và AI đồng thuận)
        if add_remove_ratio >= 0.85:
            is_anomaly = True
            rules_triggered.append("AddRemoveAnomaly")
            upsert_rule_anomaly("AddRemoveAnomaly", 0.90, "rule")
        elif add_remove_ratio >= ADD_REMOVE_RATIO_MIN and proba >= SOFT_RULE_AI_GATE:
            is_anomaly = True
            rules_triggered.append("AddRemoveAnomaly")
            upsert_rule_anomaly("AddRemoveAnomaly", max(0.82, proba), "hybrid")

        # Sắp xếp danh sách bất thường theo điểm số giảm dần
        anomalies.sort(key=lambda a: a["score"], reverse=True)

        # Tính điểm bất thường tổng hợp & mức độ rủi ro
        max_score = max((a["score"] for a in anomalies), default=0.0)
        final_proba = max(proba, max_score) if is_anomaly else proba

        if not is_anomaly:
            risk = "LOW"
        elif final_proba >= 0.75:
            risk = "HIGH"
        elif final_proba >= 0.50:
            risk = "MEDIUM"
        else:
            risk = "LOW"

        staff_id = data.get("staff_id", "?")
        print(
            f"[Predict] Staff={staff_id} | AI={proba:.4f} | Final={final_proba:.4f} | "
            f"Risk={risk} | Anomalies={len(anomalies)} | Rules={rules_triggered}"
        )

        return jsonify({
            "is_anomaly":      is_anomaly,
            "anomaly_score":   round(final_proba, 4),
            "ai_score":        round(proba, 4),
            "risk_level":      risk,
            "anomalies":       anomalies,
            "rules_triggered": rules_triggered,
            "status":          "ok",
        })

    except Exception as ex:
        print(f"[Error] {ex}")
        return jsonify({"status": "error", "message": str(ex)}), 500


# ── POST /feedback ─────────────────────────────────────────────
@app.route("/feedback", methods=["POST"])
def feedback():
    """Lưu phản hồi Đúng/Sai từ Quản lý vào feedback_data.csv kèm trọng số x5."""
    try:
        data = request.get_json(silent=True)
        if not data:
            return jsonify({"status": "error", "message": "Body rỗng"}), 400

        feedback_path = os.path.join(BASE_DIR, "feedback_data.csv")
        file_exists = os.path.exists(feedback_path)
        fieldnames = FEATURES + ["label", "anomaly_type", "sample_weight"]

        features = data.get("features", {})
        row = {feat: float(features.get(feat, 0)) for feat in FEATURES}
        row["label"] = int(data.get("actual_label", 0))
        row["anomaly_type"] = str(data.get("actual_type", "Normal"))
        row["sample_weight"] = FEEDBACK_SAMPLE_WEIGHT

        with open(feedback_path, "a", newline="", encoding="utf-8") as f:
            writer = csv.DictWriter(f, fieldnames=fieldnames)
            if not file_exists:
                writer.writeheader()
            writer.writerow(row)

        return jsonify({
            "status":  "ok",
            "message": f"Đã lưu feedback (trọng số x{int(FEEDBACK_SAMPLE_WEIGHT)})",
        })

    except Exception as ex:
        return jsonify({"status": "error", "message": str(ex)}), 500


# ── POST /retrain & GET /retrain/status ────────────────────────
_retrain_lock   = threading.Lock()
_retrain_status = {"status": "idle", "message": ""}


@app.route("/retrain", methods=["POST"])
def retrain():
    """Gộp feedback_data.csv (trọng số x5) vào training_data.csv và huấn luyện lại nền."""
    if not _retrain_lock.acquire(blocking=False):
        return jsonify({"status": "busy", "message": "Đang retrain, vui lòng đợi..."})

    def do_retrain():
        try:
            _retrain_status["status"] = "running"
            _retrain_status["message"] = "Đang gộp dữ liệu phản hồi (trọng số x5)..."

            feedback_path = os.path.join(BASE_DIR, "feedback_data.csv")
            training_path = os.path.join(BASE_DIR, "training_data.csv")

            if os.path.exists(feedback_path):
                df_old = pd.read_csv(training_path)
                if "sample_weight" not in df_old.columns:
                    df_old["sample_weight"] = 1.0

                df_feedback = pd.read_csv(feedback_path)
                if "sample_weight" not in df_feedback.columns:
                    df_feedback["sample_weight"] = FEEDBACK_SAMPLE_WEIGHT

                df_new = pd.concat([df_old, df_feedback], ignore_index=True)
                df_new.to_csv(training_path, index=False)
                os.remove(feedback_path)
                print(f"[Retrain] Đã gộp {len(df_feedback)} mẫu feedback (trọng số x5)")

            _retrain_status["message"] = "Đang huấn luyện lại Random Forest 2 tầng..."
            subprocess.run(
                [sys.executable, os.path.join(BASE_DIR, "train_model.py")],
                cwd=BASE_DIR,
                check=True,
            )

            load_models()
            _retrain_status["status"] = "done"
            _retrain_status["message"] = "Huấn luyện lại mô hình thành công!"
            print("[Retrain] Hoàn thành!")

        except Exception as ex:
            _retrain_status["status"] = "error"
            _retrain_status["message"] = str(ex)
            print(f"[Retrain] Lỗi: {ex}")
        finally:
            _retrain_lock.release()

    threading.Thread(target=do_retrain, daemon=True).start()
    return jsonify({"status": "started", "message": "Đang retrain trong nền..."})


@app.route("/retrain/status", methods=["GET"])
def retrain_status():
    return jsonify(_retrain_status)


if __name__ == "__main__":
    port = int(os.environ.get("PORT", 5050))
    app.run(host="0.0.0.0", port=port, debug=False)
