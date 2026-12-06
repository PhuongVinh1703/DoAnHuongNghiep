"""
train_model.py (v4.0)
Huấn luyện mô hình Random Forest 2 tầng phát hiện gian lận nhà hàng:
  - Tầng 1 (binary_model.pkl): Phân loại nhị phân (Normal vs Anomaly)
  - Tầng 2 (multi_model.pkl) : Phân loại đa lớp 6 hành vi gian lận
Cải tiến v4.0:
  - Loại bỏ hoàn toàn Data Leakage (fit StandardScaler chỉ trên tập Train / trong từng fold CV)
  - Hỗ trợ cột sample_weight (trọng số x5 cho dữ liệu phản hồi thực tế từ Quản lý)
  - So sánh đối chứng trực tiếp với Baseline 6 Luật thép thuần túy trên cùng tập Test
"""

import json
import os
import pickle
import numpy as np
import pandas as pd
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import (
    classification_report,
    confusion_matrix,
    f1_score,
    roc_auc_score,
)
from sklearn.model_selection import StratifiedKFold, train_test_split
from sklearn.preprocessing import LabelEncoder, StandardScaler

BASE_DIR = os.path.dirname(os.path.abspath(__file__))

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


def rule_only_predict(row) -> int:
    """Baseline chỉ dùng 6 Luật thép thuần túy để đối chứng hiệu năng với Random Forest."""
    if row["items_removed_after_confirm"] > 0:
        return 1
    if 0 < row["session_duration"] < 120:
        return 1
    if row["discount_percent"] >= 25.0:
        return 1
    if int(row["transaction_hour"]) in {0, 1, 2, 3, 4, 5, 6, 7, 23}:
        return 1
    if row["void_count"] >= 5 and row["cancel_rate"] >= 0.50:
        return 1
    if row["add_remove_ratio"] >= 0.70:
        return 1
    return 0


def main():
    print("=" * 64)
    print("  TRAINING ANOMALY DETECTION MODEL v4.0 (2-TIER RANDOM FOREST)")
    print("=" * 64)

    # ── 1. Load dữ liệu ───────────────────────────────────────────
    print("\n[1/6] Load dữ liệu...")
    csv_path = os.path.join(BASE_DIR, "training_data.csv")
    df = pd.read_csv(csv_path)

    missing = [f for f in FEATURES if f not in df.columns]
    if missing:
        raise ValueError(
            f"Thiếu feature trong CSV: {missing}. Hãy chạy lại GenerateTrainingData.py trước!"
        )

    if "sample_weight" not in df.columns:
        df["sample_weight"] = 1.0
    df["sample_weight"] = df["sample_weight"].fillna(1.0).astype(float)

    X = df[FEATURES].astype(float)
    y_binary = df["label"].astype(int)
    weights = df["sample_weight"].values

    feedback_count = int((df["sample_weight"] > 1.0).sum())
    print(f"     Tổng: {len(df)} mẫu (trong đó {feedback_count} mẫu feedback trọng số cao)")
    print(df["anomaly_type"].value_counts())

    # ── 2. Chia Train/Test TRƯỚC khi chuẩn hóa (Chống Data Leakage) ──
    print("\n[2/6] Chia tập Train/Test (80/20 Stratified) & Chuẩn hóa StandardScaler...")
    X_tr, X_te, y_tr, y_te, w_tr, w_te = train_test_split(
        X, y_binary, weights, test_size=0.2, random_state=42, stratify=y_binary
    )

    scaler = StandardScaler()
    X_tr_scaled = scaler.fit_transform(X_tr)
    X_te_scaled = scaler.transform(X_te)

    # ── 3. Train Tầng 1: Binary Classifier ────────────────────────
    print("\n[3/6] Training Binary Classifier (Normal vs Anomaly)...")
    binary_model = RandomForestClassifier(
        n_estimators=200,
        max_depth=14,
        min_samples_leaf=4,
        class_weight="balanced",
        random_state=42,
        n_jobs=-1,
    )
    binary_model.fit(X_tr_scaled, y_tr, sample_weight=w_tr)

    y_pred = binary_model.predict(X_te_scaled)
    y_proba = binary_model.predict_proba(X_te_scaled)[:, 1]
    auc = float(roc_auc_score(y_te, y_proba))
    test_f1 = float(f1_score(y_te, y_pred))
    cm = confusion_matrix(y_te, y_pred)

    # 5-Fold Stratified Cross-Validation không rò rỉ dữ liệu & có xét sample_weight
    cv = StratifiedKFold(n_splits=5, shuffle=True, random_state=42)
    fold_f1_scores = []
    for train_idx, val_idx in cv.split(X, y_binary):
        fold_scaler = StandardScaler()
        X_f_tr = fold_scaler.fit_transform(X.iloc[train_idx])
        X_f_va = fold_scaler.transform(X.iloc[val_idx])
        fold_clf = RandomForestClassifier(
            n_estimators=200,
            max_depth=14,
            min_samples_leaf=4,
            class_weight="balanced",
            random_state=42,
            n_jobs=-1,
        )
        fold_clf.fit(X_f_tr, y_binary.iloc[train_idx], sample_weight=weights[train_idx])
        fold_pred = fold_clf.predict(X_f_va)
        fold_f1_scores.append(f1_score(y_binary.iloc[val_idx], fold_pred))
    cv_f1 = float(np.mean(fold_f1_scores))

    # Đối chứng với Baseline 6 Luật thép trên cùng X_te
    y_rule_pred = X_te.apply(rule_only_predict, axis=1)
    rule_f1 = float(f1_score(y_te, y_rule_pred))

    print("\n--- Kết quả Tầng 1 (Binary Random Forest) ---")
    print(classification_report(y_te, y_pred, target_names=["Normal", "Anomaly"]))
    print(f"Confusion Matrix (TN, FP / FN, TP):\n{cm}")
    print(f"Binary AUC-ROC        : {auc:.4f}")
    print(f"Binary Test F1        : {test_f1:.4f}")
    print(f"Binary 5-Fold CV F1   : {cv_f1:.4f}")
    print(f"Rule-Only Baseline F1 : {rule_f1:.4f} (AI vượt +{test_f1 - rule_f1:.4f})")

    # ── 4. Train Tầng 2: Multiclass Classifier (6 loại gian lận) ──
    print("\n[4/6] Training Multiclass Classifier (6 loại hành vi)...")
    df_anomaly = df[df["label"] == 1].copy()
    X_anom = df_anomaly[FEATURES].astype(float)
    y_anom_raw = df_anomaly["anomaly_type"]
    w_anom = df_anomaly["sample_weight"].values

    le = LabelEncoder()
    y_anom_enc = le.fit_transform(y_anom_raw)

    X_tr2, X_te2, y_tr2, y_te2, w_tr2, _ = train_test_split(
        X_anom, y_anom_enc, w_anom, test_size=0.2, random_state=42, stratify=y_anom_enc
    )

    multi_model = RandomForestClassifier(
        n_estimators=300,
        max_depth=16,
        min_samples_leaf=3,
        class_weight="balanced",
        random_state=42,
        n_jobs=-1,
    )
    multi_model.fit(scaler.transform(X_tr2), y_tr2, sample_weight=w_tr2)

    y_pred2 = multi_model.predict(scaler.transform(X_te2))
    multi_macro_f1 = float(f1_score(y_te2, y_pred2, average="macro"))
    print(classification_report(y_te2, y_pred2, target_names=le.classes_))
    print(f"Multiclass Macro F1   : {multi_macro_f1:.4f}")

    # ── 5. Feature Importance ─────────────────────────────────────
    print("\n[5/6] Mức độ quan trọng các đặc trưng (Binary Random Forest):")
    imp = sorted(
        zip(FEATURES, binary_model.feature_importances_),
        key=lambda x: x[1],
        reverse=True,
    )
    feature_importance_dict = {}
    for feat, score in imp:
        feature_importance_dict[feat] = round(float(score), 4)
        bar = "#" * int(score * 50)
        print(f"  {feat:<30} {score:.4f}  {bar}")

    # ── 6. Lưu Artifacts & Config ─────────────────────────────────
    print("\n[6/6] Lưu mô hình & cấu hình...")
    with open(os.path.join(BASE_DIR, "binary_model.pkl"), "wb") as f:
        pickle.dump(binary_model, f)
    with open(os.path.join(BASE_DIR, "multi_model.pkl"), "wb") as f:
        pickle.dump(multi_model, f)
    with open(os.path.join(BASE_DIR, "scaler.pkl"), "wb") as f:
        pickle.dump(scaler, f)
    with open(os.path.join(BASE_DIR, "label_encoder.pkl"), "wb") as f:
        pickle.dump(le, f)

    config = {
        "features":                  FEATURES,
        "anomaly_threshold":         0.50,
        "high_risk":                 0.75,
        "anomaly_types":             list(le.classes_),
        "model_version":             "4.0",
        "auc_score":                 round(auc, 4),
        "test_f1_score":             round(test_f1, 4),
        "cv_f1_mean":                round(cv_f1, 4),
        "multiclass_macro_f1":       round(multi_macro_f1, 4),
        "rule_only_baseline_f1":     round(rule_f1, 4),
        "confusion_matrix":          cm.tolist(),
        "feature_importance":        feature_importance_dict,
        "training_samples":          int(len(df)),
        "anomaly_samples":           int((y_binary == 1).sum()),
        "feedback_samples_included": feedback_count,
    }
    with open(os.path.join(BASE_DIR, "model_config.json"), "w", encoding="utf-8") as f:
        json.dump(config, f, indent=2, ensure_ascii=False)

    print("Đã lưu xong: binary_model.pkl, multi_model.pkl, scaler.pkl, label_encoder.pkl, model_config.json")


if __name__ == "__main__":
    main()
