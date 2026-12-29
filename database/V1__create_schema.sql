-- Family Medicine Tracker: initial schema

CREATE TABLE users (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name     VARCHAR(100) NOT NULL,
    email         VARCHAR(255) NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    time_zone     VARCHAR(50)  NOT NULL DEFAULT 'Asia/Kolkata',
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- Prevents Ravi@x.com and ravi@x.com from becoming two accounts
CREATE UNIQUE INDEX ux_users_email ON users (LOWER(email));

CREATE TABLE medicines (
    id                      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id                 BIGINT        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name                    VARCHAR(150)  NOT NULL,
    person_name             VARCHAR(100)  NOT NULL,
    daily_dosage            NUMERIC(8, 2) NOT NULL,
    morning_dose            NUMERIC(8, 2),
    afternoon_dose          NUMERIC(8, 2),
    evening_dose            NUMERIC(8, 2),
    reminder_threshold_days INTEGER       NOT NULL DEFAULT 5,
    created_at              TIMESTAMPTZ   NOT NULL DEFAULT now(),
    updated_at              TIMESTAMPTZ   NOT NULL DEFAULT now(),

    CONSTRAINT chk_medicines_dosage    CHECK (daily_dosage > 0),
    CONSTRAINT chk_medicines_threshold CHECK (reminder_threshold_days BETWEEN 1 AND 365),

    -- Schedule is optional. If given, all 3 parts are needed and must add up.
    CONSTRAINT chk_medicines_schedule CHECK (
        (morning_dose IS NULL AND afternoon_dose IS NULL AND evening_dose IS NULL)
        OR
        (morning_dose IS NOT NULL AND afternoon_dose IS NOT NULL AND evening_dose IS NOT NULL
         AND morning_dose >= 0 AND afternoon_dose >= 0 AND evening_dose >= 0
         AND morning_dose + afternoon_dose + evening_dose = daily_dosage)
    )
);

CREATE INDEX ix_medicines_user_id ON medicines (user_id);

CREATE TABLE stock_transactions (
    id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    medicine_id      BIGINT        NOT NULL REFERENCES medicines (id) ON DELETE CASCADE,
    transaction_type VARCHAR(20)   NOT NULL,
    effective_date   DATE          NOT NULL,
    quantity         NUMERIC(10, 2),
    daily_dosage     NUMERIC(8, 2),
    note             VARCHAR(255),
    created_at       TIMESTAMPTZ   NOT NULL DEFAULT now(),

    -- INITIAL:       quantity = opening stock,      daily_dosage = first dosage
    -- REFILL:        quantity = tablets added
    -- CORRECTION:    quantity = tablets actually counted
    -- DOSAGE_CHANGE: daily_dosage = new dosage from effective_date
    CONSTRAINT chk_stock_transactions_shape CHECK (
        (transaction_type = 'INITIAL'
            AND quantity IS NOT NULL AND quantity > 0
            AND daily_dosage IS NOT NULL AND daily_dosage > 0)
        OR (transaction_type = 'REFILL'
            AND quantity IS NOT NULL AND quantity > 0 AND daily_dosage IS NULL)
        OR (transaction_type = 'CORRECTION'
            AND quantity IS NOT NULL AND quantity >= 0 AND daily_dosage IS NULL)
        OR (transaction_type = 'DOSAGE_CHANGE'
            AND quantity IS NULL
            AND daily_dosage IS NOT NULL AND daily_dosage > 0)
    )
);

CREATE INDEX ix_stock_transactions_history
    ON stock_transactions (medicine_id, effective_date, id);

-- Each medicine can have only one opening entry
CREATE UNIQUE INDEX ux_stock_transactions_one_initial
    ON stock_transactions (medicine_id) WHERE transaction_type = 'INITIAL';

-- History is append-only: the database itself refuses edits
CREATE FUNCTION prevent_stock_transaction_update() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'stock_transactions is append-only; add a CORRECTION instead';
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_stock_transactions_no_update
    BEFORE UPDATE ON stock_transactions
    FOR EACH ROW EXECUTE FUNCTION prevent_stock_transaction_update();

CREATE TABLE notification_subscriptions (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    BIGINT       NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    endpoint   TEXT         NOT NULL,
    p256dh_key VARCHAR(255) NOT NULL,
    auth_key   VARCHAR(255) NOT NULL,
    user_agent VARCHAR(255),
    created_at TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ  NOT NULL DEFAULT now(),

    CONSTRAINT uq_notification_subscriptions_endpoint UNIQUE (endpoint)
);

CREATE INDEX ix_notification_subscriptions_user_id ON notification_subscriptions (user_id);

CREATE TABLE notification_logs (
    id                   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    stock_transaction_id BIGINT        NOT NULL REFERENCES stock_transactions (id) ON DELETE CASCADE,
    alert_type           VARCHAR(20)   NOT NULL,
    channel              VARCHAR(10)   NOT NULL,
    status               VARCHAR(10)   NOT NULL DEFAULT 'PENDING',
    remaining_stock      NUMERIC(10, 2) NOT NULL,
    days_remaining       INTEGER       NOT NULL,
    error_message        VARCHAR(500),
    created_at           TIMESTAMPTZ   NOT NULL DEFAULT now(),
    sent_at              TIMESTAMPTZ,

    CONSTRAINT chk_notification_logs_alert_type CHECK (alert_type IN ('LOW_STOCK', 'OUT_OF_STOCK')),
    CONSTRAINT chk_notification_logs_channel    CHECK (channel IN ('PUSH', 'EMAIL')),
    CONSTRAINT chk_notification_logs_status     CHECK (status IN ('PENDING', 'SENT', 'FAILED')),
    CONSTRAINT chk_notification_logs_remaining  CHECK (remaining_stock >= 0 AND days_remaining >= 0),

    -- One alert of each type, per channel, per stock cycle
    CONSTRAINT uq_notification_logs_once UNIQUE (stock_transaction_id, alert_type, channel)
);