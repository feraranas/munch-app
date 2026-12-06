package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/skip2/go-qrcode"
	"gorm.io/gorm"
)

type QRCreateRequest struct {
	TableNumber string `json:"tableNumber,omitempty"` // Optional table identifier
}

type QRResponse struct {
	QRCodeURL   string `json:"qrCodeUrl"`
	QRID        string `json:"qrId"`
	CheckURL    string `json:"checkUrl"`
	TableNumber string `json:"tableNumber,omitempty"`
}

type CreateOrderRequest struct {
	Items          []OrderItem `json:"items"`
	Total          float64     `json:"total"`
	IdempotencyKey string      `json:"idempotencyKey,omitempty"`
}

type MenuSelectionRequest struct {
	QRID           string         `json:"qrId" binding:"required"` // QR Session ID
	SelectedItems  []SelectedItem `json:"selectedItems"`           // Array of selected items with quantities
	IdempotencyKey string         `json:"idempotencyKey,omitempty"`
}

type SelectedItem struct {
	ID       string    `json:"id"`                 // item ID
	MenuID   string    `json:"menuId"`             // Specific item ID from selection
	Qty      int       `json:"qty"`                // Quantity
	Toppings []Topping `json:"toppings,omitempty"` // Selected toppings
	// Comandera fields (A1): modifier IDs (server resolves names/prices
	// from the catalog), free-text kitchen note, course (tiempo), seat.
	Modifiers   []string `json:"modifiers,omitempty"`
	KitchenNote string   `json:"kitchenNote,omitempty"`
	Course      int      `json:"course,omitempty"`
	Seat        int      `json:"seat,omitempty"`
}

type OrderItem struct {
	ID       string    `json:"id"`
	MenuID   string    `json:"menuId"`
	Name     string    `json:"name"`
	Price    float64   `json:"price"`
	Qty      int       `json:"qty"`
	Toppings []Topping `json:"toppings,omitempty"`
	// Comandera fields (A1). Modifiers are snapshots resolved from the
	// catalog at order time (client sends IDs only); Price is per unit.
	Modifiers   []OrderModifier `json:"modifiers,omitempty"`
	KitchenNote string          `json:"kitchen_note,omitempty"`
	Course      int             `json:"course,omitempty"` // 1=entradas, 2=principal, ... (tiempos)
	Seat        int             `json:"seat,omitempty"`   // comensal number, 0 = unassigned
}

// OrderModifier is the order-line snapshot of a chosen MenuModifier.
type OrderModifier struct {
	ID    string  `json:"id"`
	Name  string  `json:"name"`
	Price float64 `json:"price"`
}

var (
	errMissingLineID = errors.New("missing line id")
	errNoValidItems  = errors.New("no valid items")
	// A1: modifier selection errors (HTTP 400 with a group-named message).
	errUnknownModifier = errors.New("unknown modifier")
	errForcedModifier  = errors.New("required modifier choice not satisfied")
)

// buildPricedOrderItems prices each selected line from the menu catalog.
// Topping and modifier prices come from the catalog, never from the request
// body. The total multiplies by quantity and is rounded to centavos so the
// stored bill matches the integer amount a later payment will charge.
func buildPricedOrderItems(db *gorm.DB, selected []SelectedItem) ([]OrderItem, float64, error) {
	var orderItems []OrderItem
	var total float64
	for _, selectedItem := range selected {
		if selectedItem.Qty <= 0 {
			continue
		}
		if selectedItem.MenuID == "" {
			return nil, 0, errMissingLineID
		}
		menuItem, err := getMenuItemByID(db, selectedItem.ID)
		if err != nil {
			continue
		}
		// Forced-choice validation: every required group attached to this
		// item must be satisfied by the client's modifier selection.
		if err := validateForcedModifierGroups(db, menuItem, selectedItem.Modifiers); err != nil {
			return nil, 0, err
		}
		mods, modsUnit, err := catalogModifiers(db, selectedItem.Modifiers)
		if err != nil {
			return nil, 0, err
		}
		toppings := catalogToppings(menuItem, selectedItem.Toppings)
		unit := lineItemUnitPrice(menuItem, toppings) + modsUnit
		orderItems = append(orderItems, OrderItem{
			ID:          menuItem.ID,
			MenuID:      selectedItem.MenuID,
			Name:        menuItem.Name,
			Price:       menuItem.Price,
			Qty:         selectedItem.Qty,
			Toppings:    toppings,
			Modifiers:   mods,
			KitchenNote: strings.TrimSpace(selectedItem.KitchenNote),
			Course:      selectedItem.Course,
			Seat:        selectedItem.Seat,
		})
		total += unit * float64(selectedItem.Qty)
	}
	if len(orderItems) == 0 {
		return nil, 0, errNoValidItems
	}
	total = float64(pesosToCentavos(total)) / 100
	return orderItems, total, nil
}

// catalogModifiers resolves modifier IDs into order-line snapshots (name and
// price from the catalog) and returns the per-unit addition. Unknown IDs are
// rejected rather than silently dropped so the kitchen ticket always matches
// what the waiter saw on the terminal.
func catalogModifiers(db *gorm.DB, ids []string) ([]OrderModifier, float64, error) {
	if len(ids) == 0 {
		return nil, 0, nil
	}
	unique := make([]string, 0, len(ids))
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		id = strings.TrimSpace(id)
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		unique = append(unique, id)
	}
	var rows []MenuModifier
	if err := db.Where("id IN ?", unique).Order("sort_order ASC, id ASC").Find(&rows).Error; err != nil {
		return nil, 0, err
	}
	if len(rows) != len(unique) {
		return nil, 0, errUnknownModifier
	}
	mods := make([]OrderModifier, 0, len(rows))
	var unit float64
	for _, row := range rows {
		mods = append(mods, OrderModifier{ID: row.ID, Name: row.Name, Price: row.Price})
		unit += row.Price
	}
	return mods, unit, nil
}

// validateForcedModifierGroups checks every required group attached to the
// item: the client's selection must name between MinSelections and
// MaxSelections modifiers of that group.
func validateForcedModifierGroups(db *gorm.DB, menuItem *MenuItem, chosenIDs []string) error {
	var groupIDs []string
	if err := db.Model(&MenuItemModifierGroup{}).
		Where("menu_item_id = ?", menuItem.ID).
		Pluck("group_id", &groupIDs).Error; err != nil {
		return err
	}
	if len(groupIDs) == 0 {
		return nil
	}
	var groups []MenuModifierGroup
	if err := db.Where("id IN ? AND required = ?", groupIDs, true).Find(&groups).Error; err != nil {
		return err
	}
	if len(groups) == 0 {
		return nil
	}
	// Which groups did the client's chosen modifiers belong to, and how
	// many selections per group?
	chosen := make(map[string]bool)
	chosenCount := make(map[string]int)
	var chosenRows []MenuModifier
	if len(chosenIDs) > 0 {
		if err := db.Where("id IN ?", chosenIDs).Find(&chosenRows).Error; err != nil {
			return err
		}
		for _, row := range chosenRows {
			chosen[row.GroupID] = true
			chosenCount[row.GroupID]++
		}
	}
	for _, group := range groups {
		minSel := group.MinSelections
		if minSel < 1 {
			minSel = 1
		}
		count := chosenCount[group.ID]
		if count < minSel {
			return fmt.Errorf("%w: missing required choice %q", errForcedModifier, group.Name)
		}
		if group.MaxSelections > 0 && count > group.MaxSelections {
			return fmt.Errorf("%w: too many choices for %q (max %d)", errForcedModifier, group.Name, group.MaxSelections)
		}
	}
	return nil
}

func lineTotalPesos(item OrderItem) float64 {
	qty := item.Qty
	if qty <= 0 {
		qty = 1
	}
	unit := lineItemUnitPrice(&MenuItem{Price: item.Price}, item.Toppings)
	for _, mod := range item.Modifiers {
		unit += mod.Price
	}
	return unit * float64(qty)
}

func (app *App) createQRSession(c *gin.Context) {
	var req QRCreateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}

	// Generate unique QR session ID
	qrID := uuid.New().String()

	// Create the check URL using QR-ID
	checkURL := app.Config.GetCheckURL(qrID)

	// Generate QR code
	qrCode, err := qrcode.Encode(checkURL, qrcode.Medium, 256)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to generate QR code"})
		return
	}

	// Convert to base64 data URL
	qrDataURL := fmt.Sprintf("data:image/png;base64,%s", base64.StdEncoding.EncodeToString(qrCode))

	// Create QR session in database
	qrSession := QRSession{
		ID:          qrID,
		QRImageData: qrDataURL,
		TableNumber: &req.TableNumber,
	}

	if err := app.DB.Create(&qrSession).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to create QR session"})
		return
	}

	response := QRResponse{
		QRCodeURL:   qrDataURL,
		QRID:        qrID,
		CheckURL:    checkURL,
		TableNumber: req.TableNumber,
	}

	c.JSON(http.StatusCreated, response)
}

func (app *App) getOrderByQR(c *gin.Context) {
	qrID := c.Param("qrId")

	// First, get the QR session
	var qrSession QRSession
	result := app.DB.First(&qrSession, "id = ?", qrID)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "QR session not found"})
		return
	}

	// If no current order, return empty state
	if qrSession.CurrentOrder == nil {
		response := map[string]interface{}{
			"qr_id":        qrSession.ID,
			"table_number": qrSession.TableNumber,
			"has_order":    false,
			"message":      "No active order for this QR code",
		}
		c.JSON(http.StatusOK, response)
		return
	}

	// Get the current order
	var order Order
	result = app.DB.First(&order, "id = ?", *qrSession.CurrentOrder)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Current order not found"})
		return
	}

	// Parse items from JSON string
	var items []OrderItem
	if err := json.Unmarshal([]byte(order.Items), &items); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to parse order items"})
		return
	}

	paidIDs, err := completedPaidItemIDs(app.DB, order.ID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load payments"})
		return
	}

	// Return order with parsed items
	response := map[string]interface{}{
		"qr_id":         qrSession.ID,
		"table_number":  qrSession.TableNumber,
		"has_order":     true,
		"paid_item_ids": paidIDs,
		"order": map[string]interface{}{
			"id":         order.ID,
			"items":      items,
			"total":      order.Total,
			"status":     order.Status,
			"created_at": order.CreatedAt,
		},
	}

	c.JSON(http.StatusOK, response)
}

func (app *App) getOrder(c *gin.Context) {
	orderID := c.Param("id")

	var order Order
	result := app.DB.First(&order, "id = ?", orderID)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Order not found"})
		return
	}

	// Parse items from JSON string
	var items []OrderItem
	if err := json.Unmarshal([]byte(order.Items), &items); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to parse order items"})
		return
	}

	// Return order with parsed items
	response := map[string]interface{}{
		"id":         order.ID,
		"items":      items,
		"total":      order.Total,
		"status":     order.Status,
		"created_at": order.CreatedAt,
	}

	c.JSON(http.StatusOK, response)
}

// idempotencyKeyFrom normalizes the order-creation idempotency key: the
// Idempotency-Key header takes precedence over the body field; an absent or
// blank key means "not retried, no dedup".
func idempotencyKeyFrom(c *gin.Context, bodyKey string) *string {
	key := strings.TrimSpace(c.GetHeader("Idempotency-Key"))
	if key == "" {
		key = strings.TrimSpace(bodyKey)
	}
	if key == "" {
		return nil
	}
	return &key
}

// createOrderRow inserts an order. When the insert collides with an existing
// order carrying the same idempotency key (client retry after network loss),
// it returns the stored row with replay=true instead of failing, so the
// client gets the same answer for the same key every time.
func (app *App) createOrderRow(order *Order) (replayed bool, err error) {
	err = app.DB.Create(order).Error
	if err == nil {
		return false, nil
	}
	if !isUniqueViolation(err) || order.IdempotencyKey == nil {
		return false, err
	}
	var existing Order
	if qerr := app.DB.First(&existing, "idempotency_key = ?", *order.IdempotencyKey).Error; qerr != nil {
		// Could not read the winner of the race; surface the original error.
		return false, err
	}
	*order = existing
	return true, nil
}

func (app *App) createOrder(c *gin.Context) {
	var req CreateOrderRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}

	// Generate unique order ID
	orderID := uuid.New().String()

	// Marshal items to JSON string
	itemsJSON, err := json.Marshal(req.Items)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to marshal items"})
		return
	}

	order := Order{
		ID:     orderID,
		Items:  string(itemsJSON),
		Total:  req.Total,
		Status: "open",
	}
	order.IdempotencyKey = idempotencyKeyFrom(c, req.IdempotencyKey)

	replayed, err := app.createOrderRow(&order)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to create order"})
		return
	}
	status := http.StatusCreated
	if replayed {
		status = http.StatusOK
	}
	c.JSON(status, order)
}

type publicModifier struct {
	ID    string  `json:"id"`
	Name  string  `json:"name"`
	Price float64 `json:"price"`
}

type publicModifierGroup struct {
	ID            string           `json:"id"`
	Name          string           `json:"name"`
	Required      bool             `json:"required"`
	MinSelections int              `json:"min_selections"`
	MaxSelections int              `json:"max_selections"`
	Modifiers     []publicModifier `json:"modifiers"`
}

type publicMenuItem struct {
	ID             string                `json:"id"`
	Name           string                `json:"name"`
	Price          float64               `json:"price"`
	Toppings       []Topping             `json:"toppings,omitempty"`
	ModifierGroups []publicModifierGroup `json:"modifier_groups,omitempty"`
}

func toPublicMenuItems(db *gorm.DB, items []MenuItem) []publicMenuItem {
	out := make([]publicMenuItem, 0, len(items))
	for _, it := range items {
		out = append(out, publicMenuItem{
			ID:       it.ID,
			Name:     it.Name,
			Price:    it.Price,
			Toppings: it.Toppings,
		})
	}
	// Attach modifier groups (N small queries; catalog is tiny in v1).
	for i := range out {
		groups, mods, err := modifierGroupsForItem(db, out[i].ID)
		if err != nil || len(groups) == 0 {
			continue
		}
		modsByGroup := make(map[string][]publicModifier, len(groups))
		for _, m := range mods {
			modsByGroup[m.GroupID] = append(modsByGroup[m.GroupID], publicModifier{ID: m.ID, Name: m.Name, Price: m.Price})
		}
		pgs := make([]publicModifierGroup, 0, len(groups))
		for _, g := range groups {
			pgs = append(pgs, publicModifierGroup{
				ID:            g.ID,
				Name:          g.Name,
				Required:      g.Required,
				MinSelections: g.MinSelections,
				MaxSelections: g.MaxSelections,
				Modifiers:     modsByGroup[g.ID],
			})
		}
		out[i].ModifierGroups = pgs
	}
	return out
}

func writeMenuError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, ErrMenuValidation):
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
	case errors.Is(err, ErrMenuConflict):
		c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
	case errors.Is(err, ErrMenuNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": err.Error()})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update menu catalog"})
	}
}

type createMenuItemRequest struct {
	ID             string    `json:"id"`
	Name           string    `json:"name"`
	Price          float64   `json:"price"`
	Toppings       []Topping `json:"toppings"`
	ModifierGroups []string  `json:"modifier_groups,omitempty"` // group IDs to attach
}

type updateMenuItemRequest struct {
	Name           *string    `json:"name"`
	Price          *float64   `json:"price"`
	Toppings       *[]Topping `json:"toppings"`
	Active         *bool      `json:"active"`
	ModifierGroups *[]string  `json:"modifier_groups,omitempty"` // present = replace attachments
}

// Get available menu items for diners/POS (active rows only).
func (app *App) getMenuItems(c *gin.Context) {
	items, err := listActiveMenuItems(app.DB)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch menu items"})
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"items": toPublicMenuItems(app.DB, items),
	})
}

func (app *App) getAdminMenuItems(c *gin.Context) {
	items, err := listAllMenuItems(app.DB)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch menu items"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (app *App) createMenuItemHandler(c *gin.Context) {
	var req createMenuItemRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request: " + err.Error()})
		return
	}
	item, err := createMenuItem(app.DB, MenuItem{
		ID:       req.ID,
		Name:     req.Name,
		Price:    req.Price,
		Toppings: req.Toppings,
	})
	if err != nil {
		writeMenuError(c, err)
		return
	}
	if err := attachModifierGroups(app.DB, []string{item.ID}, req.ModifierGroups); err != nil {
		writeMenuError(c, err)
		return
	}
	c.JSON(http.StatusCreated, item)
}

func (app *App) updateMenuItemHandler(c *gin.Context) {
	id := c.Param("id")
	var req updateMenuItemRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request: " + err.Error()})
		return
	}
	item, err := updateMenuItem(app.DB, id, MenuItemUpdate{
		Name:     req.Name,
		Price:    req.Price,
		Toppings: req.Toppings,
		Active:   req.Active,
	})
	if err != nil {
		writeMenuError(c, err)
		return
	}
	if req.ModifierGroups != nil {
		if err := app.DB.Where("menu_item_id = ?", id).Delete(&MenuItemModifierGroup{}).Error; err != nil {
			writeMenuError(c, err)
			return
		}
		if err := attachModifierGroups(app.DB, []string{id}, *req.ModifierGroups); err != nil {
			writeMenuError(c, err)
			return
		}
	}
	c.JSON(http.StatusOK, item)
}

// --- Modifier group admin CRUD (A1) ---

// ModifierGroupPayload is the group + nested modifiers + item attachments.
// ID is optional: omitted = slug from name; provided = must be snake_case.
type ModifierGroupPayload struct {
	ID            string              `json:"id,omitempty"`
	Name          string              `json:"name"`
	Required      bool                `json:"required"`
	MinSelections int                 `json:"min_selections"`
	MaxSelections int                 `json:"max_selections"`
	Modifiers     []MenuModifierInput `json:"modifiers"`
	Items         []string            `json:"items"`
}

func (p ModifierGroupPayload) toInput() MenuModifierGroupInput {
	return MenuModifierGroupInput{
		Name:          p.Name,
		Required:      p.Required,
		MinSelections: p.MinSelections,
		MaxSelections: p.MaxSelections,
		Modifiers:     p.Modifiers,
		Items:         p.Items,
	}
}

func (p ModifierGroupPayload) id() string { return p.ID }

// modifierGroupResponse is the admin wire shape: group + modifiers + items.
type modifierGroupResponse struct {
	MenuModifierGroup
	Modifiers []MenuModifier `json:"modifiers"`
	Items     []string       `json:"items"`
}

func (app *App) listModifierGroupsHandler(c *gin.Context) {
	groups, mods, err := listModifierGroups(app.DB)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch modifier groups"})
		return
	}
	modsByGroup := make(map[string][]MenuModifier, len(groups))
	for _, m := range mods {
		modsByGroup[m.GroupID] = append(modsByGroup[m.GroupID], m)
	}
	var attachments []MenuItemModifierGroup
	if err := app.DB.Find(&attachments).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch modifier attachments"})
		return
	}
	itemsByGroup := make(map[string][]string)
	for _, a := range attachments {
		itemsByGroup[a.GroupID] = append(itemsByGroup[a.GroupID], a.MenuItemID)
	}
	out := make([]modifierGroupResponse, 0, len(groups))
	for _, g := range groups {
		out = append(out, modifierGroupResponse{
			MenuModifierGroup: g,
			Modifiers:         modsByGroup[g.ID],
			Items:             itemsByGroup[g.ID],
		})
	}
	c.JSON(http.StatusOK, gin.H{"groups": out})
}

func (app *App) createModifierGroupHandler(c *gin.Context) {
	var req ModifierGroupPayload
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request: " + err.Error()})
		return
	}
	group, err := createModifierGroup(app.DB, req.ID, req.toInput())
	if err != nil {
		writeModifierError(c, err)
		return
	}
	c.JSON(http.StatusCreated, group)
}

func (app *App) updateModifierGroupHandler(c *gin.Context) {
	id := c.Param("id")
	var req ModifierGroupPayload
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request: " + err.Error()})
		return
	}
	group, err := updateModifierGroup(app.DB, id, req.toInput())
	if err != nil {
		writeModifierError(c, err)
		return
	}
	c.JSON(http.StatusOK, group)
}

func (app *App) deleteModifierGroupHandler(c *gin.Context) {
	id := c.Param("id")
	if err := deleteModifierGroup(app.DB, id); err != nil {
		writeModifierError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": id, "deleted": true})
}

func writeModifierError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, ErrModifierGroupNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": err.Error()})
	case errors.Is(err, ErrModifierGroupValidation), errors.Is(err, ErrMenuValidation):
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update modifier groups"})
	}
}

func (app *App) archiveMenuItemHandler(c *gin.Context) {
	id := c.Param("id")
	if err := archiveMenuItem(app.DB, id); err != nil {
		writeMenuError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": id, "active": false})
}

// Get all QR sessions for admin dashboard
func (app *App) getAllQRSessions(c *gin.Context) {
	var sessions []QRSession
	result := app.DB.Find(&sessions)
	if result.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch QR sessions"})
		return
	}

	// Build response with order details for each session
	// Initialize as empty slice to ensure JSON returns [] instead of null when empty
	response := make([]map[string]interface{}, 0)

	for _, session := range sessions {
		sessionData := map[string]interface{}{
			"id":           session.ID,
			"table_number": session.TableNumber,
			"created_at":   session.CreatedAt,
			"updated_at":   session.UpdatedAt,
			"has_order":    session.CurrentOrder != nil,
		}

		// If there's a current order, fetch its details
		if session.CurrentOrder != nil {
			var order Order
			orderResult := app.DB.First(&order, "id = ?", *session.CurrentOrder)
			if orderResult.Error == nil {
				// Parse items from JSON string
				var items []OrderItem
				if err := json.Unmarshal([]byte(order.Items), &items); err == nil {
					paidIDs, _ := completedPaidItemIDs(app.DB, order.ID)
					sessionData["paid_item_ids"] = paidIDs
					sessionData["order"] = map[string]interface{}{
						"id":         order.ID,
						"items":      items,
						"total":      order.Total,
						"status":     order.Status,
						"created_at": order.CreatedAt,
					}
				}
			}
		}

		response = append(response, sessionData)
	}

	c.JSON(http.StatusOK, gin.H{"sessions": response})
}

// Update existing order for a QR session
func (app *App) updateOrder(c *gin.Context) {
	var req MenuSelectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}

	// Validate the QR session exists
	var qrSession QRSession
	result := app.DB.First(&qrSession, "id = ?", req.QRID)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "QR session not found"})
		return
	}

	// Check if there's an existing order
	if qrSession.CurrentOrder == nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "No existing order to update"})
		return
	}

	// Get the existing order
	var existingOrder Order
	result = app.DB.First(&existingOrder, "id = ?", *qrSession.CurrentOrder)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Existing order not found"})
		return
	}

	orderItems, _, err := buildPricedOrderItems(app.DB, req.SelectedItems)
	if errors.Is(err, errMissingLineID) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid item: missing unique identifier"})
		return
	}
	if errors.Is(err, errForcedModifier) || errors.Is(err, errUnknownModifier) {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "No valid items selected"})
		return
	}

	// Paid or in-flight lines stay as stored. Staff can add lines, but cannot
	// delete or reprice a line that already has a payment.
	activeIDs, err := activePaymentItemIDs(app.DB, existingOrder.ID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Error al verificar pagos."})
		return
	}
	activeSet := make(map[string]struct{}, len(activeIDs))
	for _, id := range activeIDs {
		activeSet[id] = struct{}{}
	}
	incoming := make(map[string]struct{}, len(orderItems))
	for _, item := range orderItems {
		incoming[item.MenuID] = struct{}{}
	}
	for id := range activeSet {
		if _, ok := incoming[id]; !ok {
			c.JSON(http.StatusConflict, gin.H{"error": "No se puede quitar un item que ya está pagado o en proceso de pago."})
			return
		}
	}
	var existingItems []OrderItem
	if err := json.Unmarshal([]byte(existingOrder.Items), &existingItems); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Error al leer la orden."})
		return
	}
	existingByID := make(map[string]OrderItem, len(existingItems))
	for _, item := range existingItems {
		existingByID[item.MenuID] = item
	}
	var total float64
	for i, item := range orderItems {
		if _, locked := activeSet[item.MenuID]; locked {
			if prev, ok := existingByID[item.MenuID]; ok {
				orderItems[i] = prev
				item = prev
			}
		}
		total += lineTotalPesos(item)
	}
	total = float64(pesosToCentavos(total)) / 100

	// Update the existing order
	itemsJSON, err := json.Marshal(orderItems)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to marshal items"})
		return
	}

	existingOrder.Items = string(itemsJSON)
	existingOrder.Total = total

	if err := app.DB.Save(&existingOrder).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update order"})
		return
	}

	// Parse items back for response
	var responseItems []OrderItem
	if err := json.Unmarshal([]byte(existingOrder.Items), &responseItems); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to parse updated items"})
		return
	}

	response := map[string]interface{}{
		"id":         existingOrder.ID,
		"qr_session": existingOrder.QRSession,
		"items":      responseItems,
		"total":      existingOrder.Total,
		"status":     existingOrder.Status,
		"created_at": existingOrder.CreatedAt,
		"updated":    true,
	}

	c.JSON(http.StatusOK, response)
}

// Creates order from waitstaff menu selection and links to QR session
func (app *App) POSOrder(c *gin.Context) {
	var req MenuSelectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}

	// First, verify the QR session exists
	var qrSession QRSession
	result := app.DB.First(&qrSession, "id = ?", req.QRID)
	if result.Error != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "QR session not found"})
		return
	}

	orderItems, total, err := buildPricedOrderItems(app.DB, req.SelectedItems)
	if errors.Is(err, errMissingLineID) {
		log.Printf("POSOrder: selected item missing MenuID")
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid item: missing unique identifier"})
		return
	}
	if errors.Is(err, errForcedModifier) || errors.Is(err, errUnknownModifier) {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "No menu items selected"})
		return
	}

	// Generate unique order ID
	orderID := uuid.New().String()

	// Marshal items to JSON string
	itemsJSON, err := json.Marshal(orderItems)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to marshal items"})
		return
	}

	order := Order{
		ID:        orderID,
		QRSession: req.QRID,
		Items:     string(itemsJSON),
		Total:     total,
		Status:    "open",
	}
	order.IdempotencyKey = idempotencyKeyFrom(c, req.IdempotencyKey)

	replayed, err := app.createOrderRow(&order)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to create order"})
		return
	}

	// Point the QR session at the new order — but only when this call
	// actually created it. A replay of an older key must not regress
	// CurrentOrder if the table has since moved to a newer order.
	if !replayed {
		qrSession.CurrentOrder = &order.ID
		if err := app.DB.Save(&qrSession).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update QR session"})
			return
		}
	}

	// Return the created (or replayed) order with items parsed back
	var items []OrderItem
	json.Unmarshal([]byte(order.Items), &items)

	response := map[string]interface{}{
		"id":         order.ID,
		"qr_id":      order.QRSession,
		"items":      items,
		"total":      order.Total,
		"status":     order.Status,
		"created_at": order.CreatedAt,
	}

	status := http.StatusCreated
	if replayed {
		status = http.StatusOK
	}
	c.JSON(status, response)
}
