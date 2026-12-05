-- One in-flight or completed charge per order line, plus a client idempotency key
-- so a retried PaymentIntent create cannot insert a second payment row.
-- Failed/abandoned payments release their reservation rows (see payment.go).

ALTER TABLE payments ADD COLUMN IF NOT EXISTS idempotency_key TEXT;
ALTER TABLE payments ADD COLUMN IF NOT EXISTS client_secret TEXT;
ALTER TABLE payments ADD COLUMN IF NOT EXISTS amount_centavos BIGINT NOT NULL DEFAULT 0;

CREATE UNIQUE INDEX IF NOT EXISTS idx_payments_idempotency_key
    ON payments (idempotency_key);

CREATE TABLE IF NOT EXISTS payment_item_reservations (
    order_id TEXT NOT NULL,
    item_id TEXT NOT NULL,
    payment_id TEXT NOT NULL,
    PRIMARY KEY (order_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_payment_item_reservations_payment
    ON payment_item_reservations (payment_id);
