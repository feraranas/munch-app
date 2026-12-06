package main

import (
	"encoding/json"
	"net/http"
	"testing"
)

// setupModifierHTTPApp: menu + modifier tables + staff token + a table
// session, no modifier seed so tests control the catalog exactly.
func setupModifierHTTPApp(t *testing.T) (*App, string) {
	t.Helper()
	app, token := setupMenuHTTPApp(t)
	if err := app.DB.AutoMigrate(&QRSession{}, &Order{}, &Payment{}, &PaymentItemReservation{}); err != nil {
		t.Fatalf("automigrate qr session/order: %v", err)
	}
	if err := app.DB.Create(&QRSession{ID: "qr-1", TableNumber: strPtr("1")}).Error; err != nil {
		t.Fatalf("create session: %v", err)
	}
	return app, token
}

func createGroupDirect(t *testing.T, app *App, groupID string, required bool, items []string, mods []MenuModifierInput) {
	t.Helper()
	_, err := createModifierGroup(app.DB, groupID, MenuModifierGroupInput{
		Name:          groupID,
		Required:      required,
		MinSelections: 1,
		MaxSelections: 1,
		Modifiers:     mods,
		Items:         items,
	})
	if err != nil {
		t.Fatalf("createModifierGroup: %v", err)
	}
}

func posLine(itemID, menuID string, mods []string, kitchenNote string) map[string]any {
	line := map[string]any{
		"id":     itemID,
		"menuId": menuID,
		"qty":    1,
	}
	if mods != nil {
		line["modifiers"] = mods
	}
	if kitchenNote != "" {
		line["kitchenNote"] = kitchenNote
	}
	return map[string]any{
		"qrId":          "qr-1",
		"selectedItems": []any{line},
	}
}

// A forced group with no selection is rejected, naming the group.
func TestPOSOrderForcedModifierMissingRejected(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	createGroupDirect(t, app, "termino", true, []string{"burrito_pollo"}, []MenuModifierInput{
		{Name: "Medio", Price: 0},
		{Name: "Bien hecha", Price: 0},
	})

	w := doJSON(t, app, http.MethodPost, "/api/pos/order", token, posLine("burrito_pollo", "l1", nil, ""))
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d body=%s", w.Code, w.Body.String())
	}
	var body struct {
		Error string `json:"error"`
	}
	json.Unmarshal(w.Body.Bytes(), &body)
	if body.Error != "required modifier choice not satisfied: missing required choice \"termino\"" {
		t.Fatalf("unexpected error: %q", body.Error)
	}
}

// Satisfying the forced group + a priced optional modifier prices correctly:
// line = item price + modifier price; snapshot holds catalog name/price.
func TestPOSOrderModifierPricingAndSnapshot(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	// Optional paid modifier on pastor tacos.
	createGroupDirect(t, app, "extras_pastor", false, []string{"tacos_pastor"}, []MenuModifierInput{
		{Name: "Extra piña", Price: 1.50},
		{Name: "Sin cebolla", Price: 0},
	})

	// Two pastor tacos with "Extra piña" (+1.50 each) → 2 × (12.99 + 1.50).
	w := doJSON(t, app, http.MethodPost, "/api/pos/order", token, map[string]any{
		"qrId": "qr-1",
		"selectedItems": []any{
			map[string]any{
				"id":        "tacos_pastor",
				"menuId":    "l1",
				"qty":       2,
				"modifiers": []string{"extra_pina"},
			},
		},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d body=%s", w.Code, w.Body.String())
	}
	var body struct {
		Total float64     `json:"total"`
		Items []OrderItem `json:"items"`
	}
	json.Unmarshal(w.Body.Bytes(), &body)
	if body.Total != 28.98 {
		t.Fatalf("total = %v, want 28.98 (2 × (12.99 + 1.50))", body.Total)
	}
	if len(body.Items[0].Modifiers) != 1 {
		t.Fatalf("modifiers snapshot missing")
	}
	mod := body.Items[0].Modifiers[0]
	if mod.ID != "extra_pina" || mod.Name != "Extra piña" || mod.Price != 1.50 {
		t.Fatalf("modifier snapshot wrong: %+v", mod)
	}
}

// A forced group satisfied with the wrong group's modifier is still rejected.
func TestPOSOrderForcedModifierWrongGroupRejected(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	createGroupDirect(t, app, "termino", true, []string{"burrito_pollo"}, []MenuModifierInput{
		{Name: "Medio", Price: 0},
	})
	createGroupDirect(t, app, "extras", false, []string{"tacos_pastor"}, []MenuModifierInput{
		{Name: "Extra piña", Price: 1.50},
	})

	w := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posLine("burrito_pollo", "l1", []string{"extra_pina"}, ""))
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 (extras modifier does not satisfy termino), got %d body=%s", w.Code, w.Body.String())
	}
}

// Unknown modifier IDs are rejected, not silently dropped.
func TestPOSOrderUnknownModifierRejected(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	w := doJSON(t, app, http.MethodPost, "/api/pos/order", token,
		posLine("tacos_pastor", "l1", []string{"no_existe"}, ""))
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d body=%s", w.Code, w.Body.String())
	}
}

// Kitchen note, course and seat flow into the order line verbatim.
func TestPOSOrderKitchenNoteCourseSeat(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	w := doJSON(t, app, http.MethodPost, "/api/pos/order", token, map[string]any{
		"qrId": "qr-1",
		"selectedItems": []any{
			map[string]any{
				"id":          "tacos_pastor",
				"menuId":      "l1",
				"qty":         1,
				"kitchenNote": "sin cebolla, poco picante",
				"course":      2,
				"seat":        3,
			},
		},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d body=%s", w.Code, w.Body.String())
	}
	var body struct {
		Items []OrderItem `json:"items"`
	}
	json.Unmarshal(w.Body.Bytes(), &body)
	if body.Items[0].KitchenNote != "sin cebolla, poco picante" {
		t.Fatalf("kitchen note lost: %q", body.Items[0].KitchenNote)
	}
	if body.Items[0].Course != 2 || body.Items[0].Seat != 3 {
		t.Fatalf("course/seat lost: %d/%d", body.Items[0].Course, body.Items[0].Seat)
	}
}

// Admin CRUD: create group → attach to item → public menu shows it.
func TestModifierGroupCRUDAndPublicMenu(t *testing.T) {
	app, token := setupModifierHTTPApp(t)

	// Create via the API with attachments.
	w := doJSON(t, app, http.MethodPost, "/api/menu/modifier-groups", token, map[string]any{
		"id":             "termino",
		"name":           "Término",
		"required":       true,
		"min":            1,
		"min_selections": 1,
		"max_selections": 1,
		"modifiers": []map[string]any{
			{"name": "Medio", "price": 0},
			{"name": "Bien hecha", "price": 0},
		},
		"items": []string{"burrito_pollo"},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create group: %d body=%s", w.Code, w.Body.String())
	}

	// List returns the group with modifiers and attachments.
	w = doJSON(t, app, http.MethodGet, "/api/menu/modifier-groups", token, nil)
	var list struct {
		Groups []modifierGroupResponse `json:"groups"`
	}
	json.Unmarshal(w.Body.Bytes(), &list)
	if len(list.Groups) != 1 || len(list.Groups[0].Modifiers) != 2 {
		t.Fatalf("group list wrong: %+v", list)
	}
	if len(list.Groups[0].Items) != 1 || list.Groups[0].Items[0] != "burrito_pollo" {
		t.Fatalf("attachment missing: %+v", list.Groups[0].Items)
	}

	// Public menu includes the nested groups for the client UIs.
	w = doJSON(t, app, http.MethodGet, "/api/menu/items", "", nil)
	var menu struct {
		Items []publicMenuItem `json:"items"`
	}
	json.Unmarshal(w.Body.Bytes(), &menu)
	var found *publicMenuItem
	for i := range menu.Items {
		if menu.Items[i].ID == "burrito_pollo" {
			found = &menu.Items[i]
		}
	}
	if found == nil || len(found.ModifierGroups) != 1 {
		t.Fatalf("public menu missing modifier groups: %+v", found)
	}
	if !found.ModifierGroups[0].Required || len(found.ModifierGroups[0].Modifiers) != 2 {
		t.Fatalf("modifier group shape wrong: %+v", found.ModifierGroups[0])
	}
}

// updateOrder reprices modifier-inclusive lines (client totals are ignored).
func TestUpdateOrderWithModifiersServerPriced(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	createGroupDirect(t, app, "extras_pastor", false, []string{"tacos_pastor"}, []MenuModifierInput{
		{Name: "Extra piña", Price: 1.50},
	})
	order := Order{
		ID:        "o1",
		QRSession: "qr-1",
		Items:     `[{"id":"tacos_pastor","menuId":"l1","name":"Tacos al Pastor (3)","price":12.99,"qty":1}]`,
		Total:     12.99,
		Status:    "open",
	}
	if err := app.DB.Create(&order).Error; err != nil {
		t.Fatal(err)
	}
	if err := app.DB.Model(&QRSession{}).Where("id = ?", "qr-1").Update("current_order", "o1").Error; err != nil {
		t.Fatal(err)
	}

	w := doJSON(t, app, http.MethodPut, "/api/orders/update", token, map[string]any{
		"qrId": "qr-1",
		"selectedItems": []any{
			map[string]any{
				"id":        "tacos_pastor",
				"menuId":    "l1",
				"qty":       2,
				"modifiers": []string{"extra_pina"},
			},
		},
	})
	if w.Code != http.StatusOK {
		t.Fatalf("update: %d body=%s", w.Code, w.Body.String())
	}
	var body struct {
		Total float64 `json:"total"`
	}
	json.Unmarshal(w.Body.Bytes(), &body)
	if body.Total != 28.98 {
		t.Fatalf("server repriced total = %v, want 28.98", body.Total)
	}
}

// Group ID validation: uppercase names are slugged; malformed IDs rejected.
func TestModifierGroupIDValidation(t *testing.T) {
	app, token := setupModifierHTTPApp(t)
	w := doJSON(t, app, http.MethodPost, "/api/menu/modifier-groups", token, map[string]any{
		"id":        "Bad ID!",
		"name":      "Término",
		"modifiers": []map[string]any{{"name": "Medio"}},
	})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for malformed id, got %d body=%s", w.Code, w.Body.String())
	}

	// Auto-slug from name when id omitted.
	w = doJSON(t, app, http.MethodPost, "/api/menu/modifier-groups", token, map[string]any{
		"name":      "Término Carne",
		"modifiers": []map[string]any{{"name": "Medio"}},
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("auto-slug create failed: %d body=%s", w.Code, w.Body.String())
	}
}
