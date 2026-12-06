package main

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/google/uuid"
)

func setupOrderHTTPApp(t *testing.T) (*App, string) {
	t.Helper()
	app, token := setupMenuHTTPApp(t)
	if err := app.DB.AutoMigrate(&QRSession{}, &Order{}, &Payment{}, &PaymentItemReservation{}, &MenuModifierGroup{}, &MenuModifier{}, &MenuItemModifierGroup{}); err != nil {
		t.Fatalf("automigrate: %v", err)
	}
	return app, token
}

func TestUpdateOrderTotalIncludesQuantityAndCatalogToppingPrice(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := uuid.New().String()
	orderID := uuid.New().String()
	session := QRSession{ID: qrID, CurrentOrder: &orderID}
	if err := app.DB.Create(&session).Error; err != nil {
		t.Fatal(err)
	}
	order := Order{
		ID:        orderID,
		QRSession: qrID,
		Items:     `[{"id":"tacos_pastor","menuId":"line-1","name":"Tacos","price":12.99,"qty":1}]`,
		Total:     12.99,
		Status:    "open",
	}
	if err := app.DB.Create(&order).Error; err != nil {
		t.Fatal(err)
	}

	w := doJSON(t, app, http.MethodPut, "/api/orders/update", token, map[string]any{
		"qrId": qrID,
		"selectedItems": []map[string]any{
			{
				"id":     "tacos_pastor",
				"menuId": "line-1",
				"qty":    2,
				"toppings": []map[string]any{
					{"name": "Guacamole", "price": 99},
				},
			},
		},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
	var body struct {
		Total float64     `json:"total"`
		Items []OrderItem `json:"items"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Items) != 1 || len(body.Items[0].Toppings) != 1 {
		t.Fatalf("items=%+v", body.Items)
	}
	if body.Items[0].Toppings[0].Price != 2 {
		t.Fatalf("topping price=%v, want catalog 2 (not client 99)", body.Items[0].Toppings[0].Price)
	}
	if body.Items[0].Qty != 2 {
		t.Fatalf("qty=%d, want 2", body.Items[0].Qty)
	}
	// (12.99 + 2.00) * 2 = 29.98
	if pesosToCentavos(body.Total) != 2998 {
		t.Fatalf("total centavos=%d, want 2998", pesosToCentavos(body.Total))
	}
}

func TestUpdateOrderRejectsDroppingPaidLine(t *testing.T) {
	app, token := setupOrderHTTPApp(t)
	qrID := uuid.New().String()
	orderID := uuid.New().String()
	session := QRSession{ID: qrID, CurrentOrder: &orderID}
	if err := app.DB.Create(&session).Error; err != nil {
		t.Fatal(err)
	}
	order := Order{
		ID:        orderID,
		QRSession: qrID,
		Items:     `[{"id":"tacos_pastor","menuId":"line-1","name":"Tacos","price":12.99,"qty":1},{"id":"enchiladas_verdes","menuId":"line-2","name":"Enchiladas","price":14.99,"qty":1}]`,
		Total:     27.98,
		Status:    "open",
	}
	if err := app.DB.Create(&order).Error; err != nil {
		t.Fatal(err)
	}
	payment := Payment{
		ID:      uuid.New().String(),
		OrderID: orderID,
		Amount:  12.99,
		ItemIDs: []string{"line-1"},
		Status:  "completed",
	}
	if err := app.DB.Create(&payment).Error; err != nil {
		t.Fatal(err)
	}

	dropped := doJSON(t, app, http.MethodPut, "/api/orders/update", token, map[string]any{
		"qrId": qrID,
		"selectedItems": []map[string]any{
			{"id": "enchiladas_verdes", "menuId": "line-2", "qty": 1},
		},
	})
	if dropped.Code != http.StatusConflict {
		t.Fatalf("drop paid line status=%d body=%s", dropped.Code, dropped.Body.String())
	}

	kept := doJSON(t, app, http.MethodPut, "/api/orders/update", token, map[string]any{
		"qrId": qrID,
		"selectedItems": []map[string]any{
			{"id": "tacos_pastor", "menuId": "line-1", "qty": 4},
			{"id": "enchiladas_verdes", "menuId": "line-2", "qty": 2},
		},
	})
	if kept.Code != http.StatusOK {
		t.Fatalf("keep paid line status=%d body=%s", kept.Code, kept.Body.String())
	}
	var body struct {
		Items []OrderItem `json:"items"`
		Total float64     `json:"total"`
	}
	if err := json.Unmarshal(kept.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	var paidQty int
	for _, item := range body.Items {
		if item.MenuID == "line-1" {
			paidQty = item.Qty
		}
	}
	if paidQty != 1 {
		t.Fatalf("paid line qty=%d, want frozen 1", paidQty)
	}
	// frozen tacos 12.99 + enchiladas 14.99 * 2
	if pesosToCentavos(body.Total) != pesosToCentavos(12.99+14.99*2) {
		t.Fatalf("total=%v", body.Total)
	}
}
