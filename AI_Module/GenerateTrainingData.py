"""
GenerateTrainingData.py (v4.0)
Sinh tập dữ liệu huấn luyện 12.100 mẫu có vùng xám (grey-zone) và gian lận tổ hợp:
  - 7.000 mẫu Bình thường (82% tiêu chuẩn + 18% vùng xám hợp lệ: mang về nhanh, VIP, đổi món nhẹ)
  - 5.100 mẫu Bất thường chia đều cho 6 lớp (mỗi lớp 850 mẫu, gồm 70% rõ ràng + 30% gian lận tinh vi)
"""

import os
import random
import numpy as np
import pandas as pd

BASE_DIR = os.path.dirname(os.path.abspath(__file__))

random.seed(42)
np.random.seed(42)

records = []

# ─────────────────────────────────────────────────────────────
# 1. NORMAL (7.000 mẫu — 57.85%)
# ─────────────────────────────────────────────────────────────
print("Sinh dữ liệu bình thường (7.000 mẫu, có vùng xám thực tế)...")
for _ in range(7000):
    r = random.random()
    if r < 0.82:
        # Giao dịch ăn tại bàn tiêu chuẩn
        session = round(max(180, random.gauss(1800, 650)), 1)
        num_items = random.randint(2, 10)
        checkout = round(random.uniform(session * 0.05, session * 0.28), 1)
        is_perfect = random.random() < 0.80
        cancel = 0.0 if is_perfect else round(random.uniform(0.01, 0.16), 4)
        add_rem = 0.0 if is_perfect else round(random.uniform(0.02, 0.25), 4)
        discount = 0.0 if random.random() < 0.65 else round(random.uniform(2, 16), 2)
        hour = random.randint(8, 22)
        void = 0 if random.random() < 0.85 else random.randint(1, 2)
    elif r < 0.90:
        # Vùng xám hợp lệ 1: Khách mua mang về / gọi nhanh (ít món 1-3, không hủy món)
        session = round(random.uniform(75, 190), 1)
        num_items = random.randint(1, 3)
        checkout = round(random.uniform(session * 0.20, session * 0.60), 1)
        cancel = round(random.uniform(0.0, 0.06), 4)
        add_rem = round(random.uniform(0.0, 0.12), 4)
        discount = 0.0 if random.random() < 0.75 else round(random.uniform(5, 15), 2)
        hour = random.randint(8, 22)
        void = 0
    elif r < 0.95:
        # Vùng xám hợp lệ 2: Khách VIP / Voucher hợp lệ (giảm 16-27%, bàn ăn bình thường)
        session = round(max(500, random.gauss(2100, 550)), 1)
        num_items = random.randint(2, 9)
        checkout = round(random.uniform(session * 0.05, session * 0.24), 1)
        cancel = round(random.uniform(0.0, 0.15), 4)
        add_rem = round(random.uniform(0.0, 0.22), 4)
        discount = round(random.uniform(16.0, 27.0), 2)
        hour = random.randint(10, 22)
        void = 0 if random.random() < 0.80 else 1
    else:
        # Vùng xám hợp lệ 3: Bàn đông khách đổi ý trước khi gửi bếp / ăn tối muộn 22h-23h
        session = round(max(360, random.gauss(1700, 550)), 1)
        num_items = random.randint(2, 9)
        checkout = round(random.uniform(session * 0.06, session * 0.26), 1)
        cancel = round(random.uniform(0.10, 0.36), 4)
        add_rem = round(random.uniform(0.25, 0.58), 4)
        discount = 0.0 if random.random() < 0.65 else round(random.uniform(5, 16), 2)
        hour = random.choice([8, 9, 21, 22, 23])
        void = random.randint(1, 3)

    records.append({
        "session_duration":            session,
        "num_items_ordered":           num_items,
        "cancel_rate":                 cancel,
        "transaction_hour":            hour,
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            discount,
        "add_remove_ratio":            add_rem,
        "items_removed_after_confirm": 0,
        "label":                       0,
        "anomaly_type":                "Normal",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 2. ANOMALY 1: CancelAfterPayment (850 mẫu)
# ─────────────────────────────────────────────────────────────
print("Sinh CancelAfterPayment (850 mẫu)...")
for _ in range(850):
    session = round(max(400, random.gauss(2200, 650)), 1)
    checkout = round(random.uniform(session * 0.05, session * 0.22), 1)
    records.append({
        "session_duration":            session,
        "num_items_ordered":           random.randint(3, 10),
        "cancel_rate":                 round(random.uniform(0.12, 0.60), 4),
        "transaction_hour":            random.choice(list(range(8, 23)) * 5 + [0, 23]),
        "checkout_time_sec":           checkout,
        "void_count":                  random.randint(0, 3),
        "discount_percent":            0.0 if random.random() < 0.55 else round(random.uniform(2, 15), 2),
        "add_remove_ratio":            round(random.uniform(0.10, 0.48), 4),
        "items_removed_after_confirm": random.randint(1, 5),
        "label":                       1,
        "anomaly_type":                "CancelAfterPayment",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 3. ANOMALY 2: ExcessiveDiscount (850 mẫu: 70% >= 25%, 30% tinh vi 18-24.9%)
# ─────────────────────────────────────────────────────────────
print("Sinh ExcessiveDiscount (850 mẫu)...")
for i in range(850):
    is_subtle = i >= 600
    session = round(max(240, random.gauss(1800, 600)), 1)
    checkout = round(random.uniform(session * 0.05, session * 0.25), 1)
    if is_subtle:
        discount = round(random.uniform(18.0, 24.9), 2)
        void = random.randint(2, 4)
        cancel = round(random.uniform(0.18, 0.40), 4)
        add_rem = round(random.uniform(0.24, 0.50), 4)
    else:
        discount = round(random.uniform(25.0, 95.0), 2)
        void = 0 if random.random() < 0.65 else random.randint(1, 3)
        cancel = 0.0 if random.random() < 0.45 else round(random.uniform(0.01, 0.18), 4)
        add_rem = 0.0 if random.random() < 0.45 else round(random.uniform(0.01, 0.22), 4)

    records.append({
        "session_duration":            session,
        "num_items_ordered":           random.randint(2, 9),
        "cancel_rate":                 cancel,
        "transaction_hour":            random.choice(list(range(8, 23)) * 5 + [0, 23]),
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            discount,
        "add_remove_ratio":            add_rem,
        "items_removed_after_confirm": 0,
        "label":                       1,
        "anomaly_type":                "ExcessiveDiscount",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 4. ANOMALY 3: SpeedAnomaly (850 mẫu: 70% < 120s, 30% tinh vi 115-195s nhiều món)
# ─────────────────────────────────────────────────────────────
print("Sinh SpeedAnomaly (850 mẫu)...")
for i in range(850):
    is_subtle = i >= 600
    if is_subtle:
        speed = round(random.uniform(115.0, 195.0), 1)
        num_items = random.randint(5, 12)
        checkout = round(random.uniform(speed * 0.65, speed * 0.96), 1)
        void = random.randint(0, 2)
    else:
        speed = round(random.uniform(8.0, 119.0), 1)
        num_items = random.randint(4, 12)
        checkout = round(random.uniform(speed * 0.55, speed * 0.95), 1)
        void = 0 if random.random() < 0.85 else 1

    records.append({
        "session_duration":            speed,
        "num_items_ordered":           num_items,
        "cancel_rate":                 0.0 if random.random() < 0.70 else round(random.uniform(0.02, 0.16), 4),
        "transaction_hour":            random.randint(8, 22),
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            0.0 if random.random() < 0.60 else round(random.uniform(2, 12), 2),
        "add_remove_ratio":            0.0 if random.random() < 0.70 else round(random.uniform(0.02, 0.18), 4),
        "items_removed_after_confirm": 0,
        "label":                       1,
        "anomaly_type":                "SpeedAnomaly",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 5. ANOMALY 4: UnusualHours (850 mẫu)
# ─────────────────────────────────────────────────────────────
print("Sinh UnusualHours (850 mẫu)...")
unusual_hours = [0, 1, 2, 3, 4, 5, 6, 7, 23]
unusual_probs = np.array([3, 3, 3, 3, 3, 1.5, 1.5, 1, 4], dtype=float)
unusual_probs /= unusual_probs.sum()

for _ in range(850):
    session = round(max(90, random.gauss(1100, 400)), 1)
    checkout = round(random.uniform(session * 0.05, session * 0.30), 1)
    hour = int(np.random.choice(unusual_hours, p=unusual_probs))
    if hour == 23:
        cancel = round(random.uniform(0.10, 0.42), 4)
        add_rem = round(random.uniform(0.15, 0.48), 4)
        void = random.randint(1, 3)
        discount = round(random.uniform(10, 24), 2) if random.random() < 0.45 else 0.0
    else:
        cancel = 0.0 if random.random() < 0.55 else round(random.uniform(0.05, 0.35), 4)
        add_rem = 0.0 if random.random() < 0.55 else round(random.uniform(0.05, 0.35), 4)
        void = random.randint(0, 2)
        discount = 0.0 if random.random() < 0.60 else round(random.uniform(5, 18), 2)

    records.append({
        "session_duration":            session,
        "num_items_ordered":           random.randint(1, 6),
        "cancel_rate":                 cancel,
        "transaction_hour":            hour,
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            discount,
        "add_remove_ratio":            add_rem,
        "items_removed_after_confirm": 0,
        "label":                       1,
        "anomaly_type":                "UnusualHours",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 6. ANOMALY 5: FrequentCancellation (850 mẫu: 70% chuẩn, 30% tinh vi 3-4 void)
# ─────────────────────────────────────────────────────────────
print("Sinh FrequentCancellation (850 mẫu)...")
for i in range(850):
    is_subtle = i >= 600
    session = round(max(300, random.gauss(2200, 600)), 1)
    checkout = round(random.uniform(session * 0.05, session * 0.22), 1)
    if is_subtle:
        cancel = round(random.uniform(0.35, 0.49), 4)
        void = random.randint(3, 4)
        add_rem = round(random.uniform(0.35, 0.62), 4)
    else:
        cancel = round(random.uniform(0.50, 1.0), 4)
        void = random.randint(5, 15)
        add_rem = round(random.uniform(0.30, 0.68), 4)

    records.append({
        "session_duration":            session,
        "num_items_ordered":           random.randint(2, 10),
        "cancel_rate":                 cancel,
        "transaction_hour":            random.randint(8, 22),
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            0.0 if random.random() < 0.55 else round(random.uniform(2, 14), 2),
        "add_remove_ratio":            add_rem,
        "items_removed_after_confirm": 0,
        "label":                       1,
        "anomaly_type":                "FrequentCancellation",
        "sample_weight":               1.0,
    })

# ─────────────────────────────────────────────────────────────
# 7. ANOMALY 6: AddRemoveAnomaly (850 mẫu: 70% >= 70%, 30% tinh vi 55-69%)
# ─────────────────────────────────────────────────────────────
print("Sinh AddRemoveAnomaly (850 mẫu)...")
for i in range(850):
    is_subtle = i >= 600
    session = round(max(500, random.gauss(2700, 750)), 1)
    checkout = round(random.uniform(session * 0.05, session * 0.22), 1)
    if is_subtle:
        add_rem = round(random.uniform(0.55, 0.69), 4)
        cancel = round(random.uniform(0.28, 0.44), 4)
        void = random.randint(2, 3)
    else:
        add_rem = round(random.uniform(0.70, 1.0), 4)
        cancel = round(random.uniform(0.20, 0.45), 4)
        void = random.randint(0, 2)

    records.append({
        "session_duration":            session,
        "num_items_ordered":           random.randint(3, 10),
        "cancel_rate":                 cancel,
        "transaction_hour":            random.randint(8, 22),
        "checkout_time_sec":           checkout,
        "void_count":                  void,
        "discount_percent":            0.0 if random.random() < 0.55 else round(random.uniform(2, 14), 2),
        "add_remove_ratio":            add_rem,
        "items_removed_after_confirm": 0 if random.random() < 0.90 else 1,
        "label":                       1,
        "anomaly_type":                "AddRemoveAnomaly",
        "sample_weight":               1.0,
    })

df = pd.DataFrame(records).sample(frac=1, random_state=42).reset_index(drop=True)
out_csv = os.path.join(BASE_DIR, "training_data.csv")
df.to_csv(out_csv, index=False)

print(f"\nTổng số mẫu: {len(df)} — Đã lưu tại {out_csv}")
print(df["anomaly_type"].value_counts())
