package main

import (
	"fmt"
	"sync"
	"testing"
	"time"
)

// TestHubMutationsStayOnRunLoop hammers join, per-session broadcast, and
// connected-user lookups. go test -race fails if a client goroutine touches
// the hub maps.
func TestHubMutationsStayOnRunLoop(t *testing.T) {
	hub := NewHub(nil)
	go hub.Run()
	t.Cleanup(func() { close(hub.done) })

	const n = 8
	clients := make([]*Client, n)
	for i := 0; i < n; i++ {
		client := &Client{
			hub:  hub,
			send: make(chan []byte, 1024),
			user: User{ID: fmt.Sprintf("u%d", i), QRSession: "sess"},
		}
		clients[i] = client
		go func(send <-chan []byte) {
			for range send {
			}
		}(client.send)
		hub.register <- client
	}

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if hub.userConnected("sess", "u0") && hub.userConnected("sess", "u7") {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !hub.userConnected("sess", "u0") {
		t.Fatal("client u0 never registered")
	}

	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			for k := 0; k < 40; k++ {
				hub.enqueueSessionBroadcast("sess", []byte(`{"type":"item_selection"}`), clients[i])
				if !hub.userConnected("sess", clients[i].user.ID) {
					t.Errorf("user %s not connected", clients[i].user.ID)
				}
			}
		}(i)
	}
	wg.Wait()

	for _, client := range clients {
		hub.unregister <- client
	}
	time.Sleep(20 * time.Millisecond)
}
