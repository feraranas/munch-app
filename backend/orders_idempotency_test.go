package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
)

// createTestSession makes a fresh table session for order-creation tests.
func createTestSession(t *testing.T, app *App) string {
	t.Helper()
	session := QRSession{
		ID:          "qr-" + uuid.New().String(),
		TableNumber: strPtr("4"),
	}
	if err := app.DB.Create(&session).Error; err != nil {
		t.Fatalf("create qr session: %v", err)
	}
	return session.ID
}

func strPtr(s string) *string { return &s }

func posOrderPayload(qrID, idempotencyKey string) map[string]any {
	body := map[string]any{
		"qrId": qrID,
		"selectedItems": []map[string]any{
			{"id": "tacos_pastor", "menuId": "line-1", "qty": 2},
		},
	}
	if idempotencyKey != "" {
		body["idempotencyKey"] = idempotencyKey
	}
	return body
}

func decodePOSOrder(t *testing.T, w *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var payload map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode order: %v body=%s", err, w.Body.String())
	}
	return payload
}

func currentOrderID(t *testing.T, app *App, qrID string) *string {
	t.Helper()
	var session QRSession
	if err := app.DB.First(&session, "id = ?", qrID).Error; err != nil {
		t.Fatalf("load session: %v", err)
	}
	return session.CurrentOrder
}

func orderCount(t *testing.T, app *App) int64 {
	t.Helper()
	var count int64
	if err := app.DB.Model(&Order{}).Count(&count).Error; err != nil {
		t.Fatalf("count orders: %v", err)
	}
	return count
}

// A retried POS order with the same idempotency key must return the SAME
// order (200), never create a second one, and never re-point the table.
func TestPOSOrderIdempotencyReplaysSameOrder(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := createTestSession(t, app)

	first := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "retry-key-1"))
	if first.Code != http.StatusCreated {
		t.Fatalf("first create: status %d body=%s", first.Code, first.Body.String())
	}
	firstOrder := decodePOSOrder(t, first)
	firstID, _ := firstOrder["id"].(string)

	second := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "retry-key-1"))
	if second.Code != http.StatusOK {
		t.Fatalf("replay: expected 200, got %d body=%s", second.Code, second.Body.String())
	}
	replayed := decodePOSOrder(t, second)
	if replayed["id"] != firstID {
		t.Fatalf("replay returned different order: %v vs %v", replayed["id"], firstID)
	}

	if n := orderCount(t, app); n != 1 {
		t.Fatalf("expected 1 order after retry, got %d", n)
	}
	if got := currentOrderID(t, app, qrID); got == nil || *got != firstID {
		t.Fatalf("session current order = %v, want %s", got, firstID)
	}
}

// A replay of an OLD key after the table moved to a newer order must NOT
// regress the table's CurrentOrder.
func TestPOSOrderIdempotencyDoesNotRegressCurrentOrder(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := createTestSession(t, app)

	older := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "key-old"))
	if older.Code != http.StatusCreated {
		t.Fatalf("older create: status %d body=%s", older.Code, older.Body.String())
	}
	olderID, _ := decodePOSOrder(t, older)["id"].(string)

	newer := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "key-new"))
	if newer.Code != http.StatusCreated {
		t.Fatalf("newer create: status %d body=%s", newer.Code, newer.Body.String())
	}
	newerID, _ := decodePOSOrder(t, newer)["id"].(string)

	replay := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "key-old"))
	if replay.Code != http.StatusOK {
		t.Fatalf("replay: expected 200, got %d body=%s", replay.Code, replay.Body.String())
	}
	if got := currentOrderID(t, app, qrID); got == nil || *got != newerID {
		t.Fatalf("replay regressed current order: got %v, want %s (older was %s)", got, newerID, olderID)
	}
	if n := orderCount(t, app); n != 2 {
		t.Fatalf("expected 2 distinct orders, got %d", n)
	}
}

// Distinct keys are distinct orders; header takes precedence over body.
func TestPOSOrderIdempotencyHeaderKeyWinsOverBodyKey(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := createTestSession(t, app)

	body := posOrderPayload(qrID, "body-key")
	b, err := json.Marshal(body)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	req := httptest.NewRequest(http.MethodPost, "/api/pos/order", bytes.NewReader(b))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Idempotency-Key", "header-key")
	w := httptest.NewRecorder()
	app.Router.ServeHTTP(w, req)
	if w.Code != http.StatusCreated {
		t.Fatalf("header create: status %d body=%s", w.Code, w.Body.String())
	}

	// Replay with the body key only → distinct order (201), proving the
	// header key (not the body key) was used for the first call.
	again := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posOrderPayload(qrID, "body-key"))
	if again.Code != http.StatusCreated {
		t.Fatalf("body-key call: expected 201 (distinct order), got %d body=%s", again.Code, again.Body.String())
	}

	// Replay with the same header key → same order (200).
	hb, err := json.Marshal(posOrderPayload(qrID, "unused"))
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	replay := httptest.NewRequest(http.MethodPost, "/api/pos/order", bytes.NewReader(hb))
	replay.Header.Set("Content-Type", "application/json")
	replay.Header.Set("Authorization", "Bearer "+token)
	replay.Header.Set("Idempotency-Key", "header-key")
	w2 := httptest.NewRecorder()
	app.Router.ServeHTTP(w2, replay)
	if w2.Code != http.StatusOK {
		t.Fatalf("header-key replay: expected 200, got %d body=%s", w2.Code, w2.Body.String())
	}

	if n := orderCount(t, app); n != 2 {
		t.Fatalf("expected 2 orders (header-key, body-key), got %d", n)
	}
}

// No key at all behaves exactly as before: always a fresh order.
func TestPOSOrderWithoutIdempotencyKeyCreatesFreshOrders(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := createTestSession(t, app)

	for i := 0; i < 2; i++ {
		w := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
			posOrderPayload(qrID, ""))
		if w.Code != http.StatusCreated {
			t.Fatalf("create %d: status %d body=%s", i, w.Code, w.Body.String())
		}
	}
	if n := orderCount(t, app); n != 2 {
		t.Fatalf("expected 2 orders without keys, got %d", n)
	}
}

// The legacy /api/orders creation endpoint honors the same contract.
func TestCreateOrderIdempotency(t *testing.T) {
	app, token := setupOrderHTTPApp(t)

	makeBody := func() map[string]any {
		return map[string]any{
			"items": []map[string]any{
				{"id": "l1", "menuId": "tacos_pastor", "name": "Tacos al Pastor (3)", "price": 12.99, "qty": 1},
			},
			"total":          12.99,
			"idempotencyKey": "legacy-key",
		}
	}

	first := doJSON(t, app, http.MethodPost, "/api/orders", token, makeBody())
	if first.Code != http.StatusCreated {
		t.Fatalf("first create: status %d body=%s", first.Code, first.Body.String())
	}
	var firstOrder Order
	if err := json.Unmarshal(first.Body.Bytes(), &firstOrder); err != nil {
		t.Fatalf("decode: %v body=%s", err, first.Body.String())
	}

	second := doJSON(t, app, http.MethodPost, "/api/orders", token, makeBody())
	if second.Code != http.StatusOK {
		t.Fatalf("replay: expected 200, got %d body=%s", second.Code, second.Body.String())
	}
	var replayedOrder Order
	if err := json.Unmarshal(second.Body.Bytes(), &replayedOrder); err != nil {
		t.Fatalf("decode: %v body=%s", err, second.Body.String())
	}
	if replayedOrder.ID != firstOrder.ID {
		t.Fatalf("replay returned different order %s vs %s", replayedOrder.ID, firstOrder.ID)
	}
	if n := orderCount(t, app); n != 1 {
		t.Fatalf("expected 1 order after retry, got %d", n)
	}
}
