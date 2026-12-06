package main

import (
	"errors"
	"fmt"
	"regexp"
	"strings"

	"gorm.io/gorm"
)

var (
	ErrModifierGroupValidation = errors.New("invalid modifier group")
	ErrModifierGroupNotFound   = errors.New("modifier group not found")
	ErrModifierNotFound        = errors.New("modifier not found")
)

var modifierGroupIDPattern = regexp.MustCompile(`^[a-z0-9]+(?:_[a-z0-9]+)*$`)

// MenuModifierGroupInput is the create/replace payload for a group with its
// modifiers nested (replaces the group's modifier list wholesale).
type MenuModifierGroupInput struct {
	Name          string              `json:"name"`
	Required      bool                `json:"required"`
	MinSelections int                 `json:"min_selections"`
	MaxSelections int                 `json:"max_selections"`
	Modifiers     []MenuModifierInput `json:"modifiers"`
	Items         []string            `json:"items"` // menu item IDs to attach to (replaces attachment)
}

type MenuModifierInput struct {
	ID    string  `json:"id,omitempty"` // optional explicit slug
	Name  string  `json:"name"`
	Price float64 `json:"price"`
}

func slugifyModifierID(name string, fallback string) string {
	// Transliterate MX Spanish first (ñ→n, accents→plain) so slugs match
	// what a client would naturally type ("Extra piña" → "extra_pina").
	replacer := strings.NewReplacer(
		"á", "a", "é", "e", "í", "i", "ó", "o", "ú", "u", "ü", "u", "ñ", "n",
		"Á", "a", "É", "e", "Í", "i", "Ó", "o", "Ú", "u", "Ü", "u", "Ñ", "n",
	)
	s := strings.ToLower(replacer.Replace(strings.TrimSpace(name)))
	var b strings.Builder
	prevUnderscore := false
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z' || r >= '0' && r <= '9':
			b.WriteRune(r)
			prevUnderscore = false
		default:
			if !prevUnderscore && b.Len() > 0 {
				b.WriteByte('_')
				prevUnderscore = true
			}
		}
	}
	out := b.String()
	if out == "" {
		out = fallback
	}
	return out
}

func validateModifierGroupInput(input MenuModifierGroupInput) error {
	if strings.TrimSpace(input.Name) == "" {
		return fmt.Errorf("%w: name is required", ErrModifierGroupValidation)
	}
	if len(input.Modifiers) == 0 {
		return fmt.Errorf("%w: at least one modifier is required", ErrModifierGroupValidation)
	}
	if input.MinSelections < 0 || input.MaxSelections < 0 {
		return fmt.Errorf("%w: selections must be >= 0", ErrModifierGroupValidation)
	}
	if input.MaxSelections > 0 && input.MaxSelections < input.MinSelections {
		return fmt.Errorf("%w: max_selections must be >= min_selections", ErrModifierGroupValidation)
	}
	names := make(map[string]bool, len(input.Modifiers))
	for _, mod := range input.Modifiers {
		if strings.TrimSpace(mod.Name) == "" {
			return fmt.Errorf("%w: modifier name is required", ErrModifierGroupValidation)
		}
		if mod.Price < 0 {
			return fmt.Errorf("%w: modifier price must be >= 0", ErrModifierGroupValidation)
		}
		if names[mod.Name] {
			return fmt.Errorf("%w: duplicate modifier name %q", ErrModifierGroupValidation, mod.Name)
		}
		names[mod.Name] = true
	}
	return nil
}

// createModifierGroup stores the group, its modifiers, and the item
// attachments — all in one transaction.
func createModifierGroup(db *gorm.DB, groupID string, input MenuModifierGroupInput) (*MenuModifierGroup, error) {
	if err := validateModifierGroupInput(input); err != nil {
		return nil, err
	}
	if groupID == "" {
		groupID = slugifyModifierID(input.Name, "grupo")
	}
	if !modifierGroupIDPattern.MatchString(groupID) {
		return nil, fmt.Errorf("%w: id must be lowercase snake_case", ErrModifierGroupValidation)
	}

	group := MenuModifierGroup{
		ID:            groupID,
		Name:          strings.TrimSpace(input.Name),
		Required:      input.Required,
		MinSelections: input.MinSelections,
		MaxSelections: input.MaxSelections,
	}
	err := db.Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(&group).Error; err != nil {
			return err
		}
		for i, mod := range input.Modifiers {
			row := MenuModifier{
				ID:        slugifyModifierID(mod.Name, fmt.Sprintf("mod_%d", i)),
				GroupID:   group.ID,
				Name:      strings.TrimSpace(mod.Name),
				Price:     mod.Price,
				SortOrder: i,
			}
			// Disambiguate identical names across groups by prefixing the
			// group id; slug collisions inside a group stay an error.
			if err := tx.Create(&row).Error; err != nil {
				if isUniqueViolation(err) {
					row.ID = group.ID + "_" + row.ID
					if err2 := tx.Create(&row).Error; err2 != nil {
						return err2
					}
				} else {
					return err
				}
			}
		}
		return attachModifierGroups(tx, input.Items, []string{group.ID})
	})
	if err != nil {
		return nil, err
	}
	return &group, nil
}

// updateModifierGroup replaces group fields and its modifier list, and
// re-attaches items when the payload names them.
func updateModifierGroup(db *gorm.DB, id string, input MenuModifierGroupInput) (*MenuModifierGroup, error) {
	if err := validateModifierGroupInput(input); err != nil {
		return nil, err
	}
	var group MenuModifierGroup
	if err := db.First(&group, "id = ?", id).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrModifierGroupNotFound
		}
		return nil, err
	}
	err := db.Transaction(func(tx *gorm.DB) error {
		group.Name = strings.TrimSpace(input.Name)
		group.Required = input.Required
		group.MinSelections = input.MinSelections
		group.MaxSelections = input.MaxSelections
		if err := tx.Save(&group).Error; err != nil {
			return err
		}
		// Replace the modifier list wholesale (simple, explicit).
		if err := tx.Where("group_id = ?", id).Delete(&MenuModifier{}).Error; err != nil {
			return err
		}
		for i, mod := range input.Modifiers {
			row := MenuModifier{
				ID:        slugifyModifierID(mod.Name, fmt.Sprintf("mod_%d", i)),
				GroupID:   id,
				Name:      strings.TrimSpace(mod.Name),
				Price:     mod.Price,
				SortOrder: i,
			}
			if err := tx.Create(&row).Error; err != nil {
				if isUniqueViolation(err) {
					row.ID = id + "_" + row.ID
					if err2 := tx.Create(&row).Error; err2 != nil {
						return err2
					}
				} else {
					return err
				}
			}
		}
		if len(input.Items) > 0 {
			if err := tx.Where("group_id = ?", id).Delete(&MenuItemModifierGroup{}).Error; err != nil {
				return err
			}
			return attachModifierGroups(tx, input.Items, []string{id})
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &group, nil
}

// attachModifierGroups replaces the items' modifier-group attachments with
// the given list (item ↔ group join rows). Empty item IDs are ignored;
// unknown item IDs are an error so typos don't silently vanish.
func attachModifierGroups(tx *gorm.DB, itemIDs []string, groupIDs []string) error {
	if len(itemIDs) == 0 || len(groupIDs) == 0 {
		return nil
	}
	var count int64
	if err := tx.Model(&MenuItem{}).Where("id IN ?", itemIDs).Count(&count).Error; err != nil {
		return err
	}
	if int(count) != len(uniqueStrings(itemIDs)) {
		return fmt.Errorf("%w: unknown menu item in modifier attachment", ErrMenuValidation)
	}
	for _, itemID := range uniqueStrings(itemIDs) {
		for _, groupID := range groupIDs {
			row := MenuItemModifierGroup{MenuItemID: itemID, GroupID: groupID}
			if err := tx.Create(&row).Error; err != nil && !isUniqueViolation(err) {
				return err
			}
		}
	}
	return nil
}

func uniqueStrings(in []string) []string {
	seen := make(map[string]bool, len(in))
	out := make([]string, 0, len(in))
	for _, s := range in {
		if s == "" || seen[s] {
			continue
		}
		seen[s] = true
		out = append(out, s)
	}
	return out
}

// listModifierGroups returns all groups with their modifiers ordered.
func listModifierGroups(db *gorm.DB) ([]MenuModifierGroup, []MenuModifier, error) {
	var groups []MenuModifierGroup
	if err := db.Order("name ASC").Find(&groups).Error; err != nil {
		return nil, nil, err
	}
	var mods []MenuModifier
	if err := db.Order("sort_order ASC, id ASC").Find(&mods).Error; err != nil {
		return nil, nil, err
	}
	return groups, mods, nil
}

// deleteModifierGroup removes the group, its modifiers, and all attachments.
func deleteModifierGroup(db *gorm.DB, id string) error {
	return db.Transaction(func(tx *gorm.DB) error {
		var group MenuModifierGroup
		if err := tx.First(&group, "id = ?", id).Error; err != nil {
			if errors.Is(err, gorm.ErrRecordNotFound) {
				return ErrModifierGroupNotFound
			}
			return err
		}
		if err := tx.Where("group_id = ?", id).Delete(&MenuModifier{}).Error; err != nil {
			return err
		}
		if err := tx.Where("group_id = ?", id).Delete(&MenuItemModifierGroup{}).Error; err != nil {
			return err
		}
		return tx.Delete(&group).Error
	})
}

// modifierGroupsForItem loads the modifier groups (with modifiers) attached
// to one menu item, for menu responses.
func modifierGroupsForItem(db *gorm.DB, itemID string) ([]MenuModifierGroup, []MenuModifier, error) {
	var groupIDs []string
	if err := db.Model(&MenuItemModifierGroup{}).
		Where("menu_item_id = ?", itemID).
		Pluck("group_id", &groupIDs).Error; err != nil {
		return nil, nil, err
	}
	if len(groupIDs) == 0 {
		return nil, nil, nil
	}
	var groups []MenuModifierGroup
	if err := db.Where("id IN ?", groupIDs).Order("name ASC").Find(&groups).Error; err != nil {
		return nil, nil, err
	}
	var mods []MenuModifier
	if err := db.Where("group_id IN ?", groupIDs).Order("sort_order ASC, id ASC").Find(&mods).Error; err != nil {
		return nil, nil, err
	}
	return groups, mods, nil
}
