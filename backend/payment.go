package main

import (
	"errors"
	"fmt"
	"math"
	"strings"

	"github.com/google/uuid"
	"gorm.io/gorm"
)

func uniqueNonEmpty(ids []string) []string {
	seen := make(map[string]struct{}, len(ids))
	out := make([]string, 0, len(ids))
	for _, id := range ids {
		if id == "" {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		out = append(out, id)
	}
	return out
}

func amountForMenuIDs(items []OrderItem, ids []string) (float64, error) {
	want := make(map[string]struct{}, len(ids))
	for _, id := range ids {
		want[id] = struct{}{}
	}
	var sum float64
	found := 0
	for i := range items {
		if _, ok := want[items[i].MenuID]; !ok {
			continue
		}
		qty := items[i].Qty
		if qty <= 0 {
			qty = 1
		}
		sum += lineItemUnitPrice(&MenuItem{Price: items[i].Price}, items[i].Toppings) * float64(qty)
		found++
	}
	if found != len(ids) {
		return 0, fmt.Errorf("unknown item on order")
	}
	return sum, nil
}

func completedPaidItemIDs(db *gorm.DB, orderID string) ([]string, error) {
	var payments []Payment
	if err := db.Where("order_id = ? AND status = ?", orderID, "completed").Find(&payments).Error; err != nil {
		return nil, err
	}
	var ids []string
	for _, p := range payments {
		ids = append(ids, p.ItemIDs...)
	}
	return uniqueNonEmpty(ids), nil
}

func containsAny(have []string, want []string) bool {
	set := make(map[string]struct{}, len(have))
	for _, id := range have {
		set[id] = struct{}{}
	}
	for _, id := range want {
		if _, ok := set[id]; ok {
			return true
		}
	}
	return false
}

func allOrderItemsPaid(items []OrderItem, paid []string) bool {
	if len(items) == 0 {
		return false
	}
	set := make(map[string]struct{}, len(paid))
	for _, id := range paid {
		set[id] = struct{}{}
	}
	for _, it := range items {
		if _, ok := set[it.MenuID]; !ok {
			return false
		}
	}
	return true
}

// pesosToCentavos converts a peso amount to Stripe integer centavos (MXN).
func pesosToCentavos(pesos float64) int64 {
	return int64(math.Round(pesos * 100))
}

// completePaymentFromItems marks a pending payment completed and, when every
// order line is covered by completed payments, sets the order status to paid.
// Idempotent if the payment is already completed.
func (app *App) completePaymentFromItems(payment *Payment, order *Order, items []OrderItem, alreadyPaid []string, txID string, providerJSON string) error {
	if payment.Status == "completed" {
		return nil
	}
	payment.Status = "completed"
	if txID != "" {
		payment.TransactionID = txID
	}
	if providerJSON != "" {
		payment.ProviderResponse = providerJSON
	}
	if err := app.DB.Save(payment).Error; err != nil {
		return err
	}
	paidNow := append(append([]string{}, alreadyPaid...), payment.ItemIDs...)
	if allOrderItemsPaid(items, paidNow) {
		if err := app.DB.Model(order).Update("status", "paid").Error; err != nil {
			return err
		}
	}
	return nil
}

// markPaymentFailed sets a payment to failed (idempotent if already terminal),
// frees its idempotency key, and releases line reservations so the items can
// be paid again.
func (app *App) markPaymentFailed(payment *Payment, errMsg string, providerJSON string) error {
	if payment.Status == "completed" || payment.Status == "failed" {
		return nil
	}
	updates := map[string]any{
		"status":          "failed",
		"error_message":   errMsg,
		"idempotency_key": gorm.Expr("NULL"),
	}
	if providerJSON != "" {
		updates["provider_response"] = providerJSON
	}
	res := app.DB.Model(&Payment{}).Where("id = ? AND status = ?", payment.ID, "pending").Updates(updates)
	if res.Error != nil {
		return res.Error
	}
	if err := app.releasePaymentItems(payment.ID); err != nil {
		return err
	}
	payment.Status = "failed"
	payment.ErrorMessage = errMsg
	payment.IdempotencyKey = nil
	return nil
}

func (app *App) releasePaymentItems(paymentID string) error {
	return app.DB.Where("payment_id = ?", paymentID).Delete(&PaymentItemReservation{}).Error
}

func activePaymentItemIDs(db *gorm.DB, orderID string) ([]string, error) {
	var payments []Payment
	if err := db.Where("order_id = ? AND status IN ?", orderID, []string{"pending", "completed"}).Find(&payments).Error; err != nil {
		return nil, err
	}
	var ids []string
	for _, payment := range payments {
		ids = append(ids, payment.ItemIDs...)
	}
	return uniqueNonEmpty(ids), nil
}

func sameItemSet(a, b []string) bool {
	aa := uniqueNonEmpty(a)
	bb := uniqueNonEmpty(b)
	if len(aa) != len(bb) {
		return false
	}
	set := make(map[string]struct{}, len(aa))
	for _, id := range aa {
		set[id] = struct{}{}
	}
	for _, id := range bb {
		if _, ok := set[id]; !ok {
			return false
		}
	}
	return true
}

func findPaymentByIdempotencyKey(db *gorm.DB, key string) (*Payment, error) {
	var payment Payment
	err := db.Where("idempotency_key = ?", key).First(&payment).Error
	if err != nil {
		return nil, err
	}
	return &payment, nil
}

func isUniqueViolation(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, gorm.ErrDuplicatedKey) {
		return true
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "unique") || strings.Contains(msg, "constraint failed")
}

type paymentBeginError struct {
	status int
	body   map[string]string
}

// beginPayment inserts a pending payment and reserves its lines.
// created is false when an existing non-failed payment for the same
// idempotency key is returned instead of inserting a new row.
func (app *App) beginPayment(orderID string, itemIDs []string, amountPesos float64, amountCentavos int64, idemKey string) (*Payment, bool, *paymentBeginError) {
	var keyPtr *string
	if idemKey != "" {
		key := idemKey
		keyPtr = &key
		existing, err := findPaymentByIdempotencyKey(app.DB, idemKey)
		switch {
		case err == nil && (existing.OrderID != orderID || !sameItemSet(existing.ItemIDs, itemIDs)):
			return nil, false, &paymentBeginError{
				status: 409,
				body:   map[string]string{"error": "La llave de idempotencia ya se usó para otro pago."},
			}
		case err == nil && existing.Status != "failed":
			return existing, false, nil
		case err == nil:
			if uerr := app.DB.Model(&Payment{}).Where("id = ?", existing.ID).Update("idempotency_key", gorm.Expr("NULL")).Error; uerr != nil {
				return nil, false, &paymentBeginError{status: 500, body: map[string]string{"error": "Error al verificar el pago."}}
			}
		case !errors.Is(err, gorm.ErrRecordNotFound):
			return nil, false, &paymentBeginError{status: 500, body: map[string]string{"error": "Error al verificar el pago."}}
		}
	}

	active, err := activePaymentItemIDs(app.DB, orderID)
	if err != nil {
		return nil, false, &paymentBeginError{status: 500, body: map[string]string{"error": "Error al verificar pagos."}}
	}
	if containsAny(active, itemIDs) {
		// A concurrent request with this same key may have committed between the
		// lookup above and this check. Replay that payment instead of 409.
		if existing, replayErr := app.replayIdempotentPayment(orderID, itemIDs, idemKey); replayErr != nil {
			return nil, false, replayErr
		} else if existing != nil {
			return existing, false, nil
		}
		return nil, false, &paymentBeginError{status: 409, body: map[string]string{"error": "Uno o más items ya fueron pagados."}}
	}

	payment := &Payment{
		ID:             uuid.New().String(),
		OrderID:        orderID,
		Amount:         amountPesos,
		AmountCentavos: amountCentavos,
		ItemIDs:        itemIDs,
		Status:         "pending",
		IdempotencyKey: keyPtr,
	}
	txErr := app.DB.Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(payment).Error; err != nil {
			return err
		}
		for _, id := range itemIDs {
			row := PaymentItemReservation{OrderID: orderID, ItemID: id, PaymentID: payment.ID}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
		}
		return nil
	})
	if txErr != nil {
		if isUniqueViolation(txErr) && idemKey != "" {
			if existing, ferr := findPaymentByIdempotencyKey(app.DB, idemKey); ferr == nil && existing.Status != "failed" {
				return existing, false, nil
			}
		}
		if isUniqueViolation(txErr) {
			return nil, false, &paymentBeginError{status: 409, body: map[string]string{"error": "Uno o más items ya fueron pagados."}}
		}
		return nil, false, &paymentBeginError{status: 500, body: map[string]string{"error": "Error al registrar el pago."}}
	}
	return payment, true, nil
}

// replayIdempotentPayment returns a non-failed payment already stored for key
// when it belongs to this order and line set. A nil payment and nil error means
// there is nothing to replay.
func (app *App) replayIdempotentPayment(orderID string, itemIDs []string, idemKey string) (*Payment, *paymentBeginError) {
	if idemKey == "" {
		return nil, nil
	}
	existing, err := findPaymentByIdempotencyKey(app.DB, idemKey)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, &paymentBeginError{status: 500, body: map[string]string{"error": "Error al verificar el pago."}}
	}
	if existing.OrderID != orderID || !sameItemSet(existing.ItemIDs, itemIDs) {
		return nil, &paymentBeginError{
			status: 409,
			body:   map[string]string{"error": "La llave de idempotencia ya se usó para otro pago."},
		}
	}
	if existing.Status == "failed" {
		return nil, nil
	}
	return existing, nil
}
