package daemon

import (
	"context"
	"testing"
	"time"
)

func TestEventStoreWait(t *testing.T) {
	store := NewEventStore()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	done := make(chan EventBatch, 1)
	go func() { done <- store.Wait(ctx, 0) }()
	store.Emit("connected", map[string]bool{"ok": true})
	batch := <-done
	if len(batch.Events) != 1 || batch.Events[0].Type != "connected" || batch.Next != 1 {
		t.Fatalf("unexpected batch: %#v", batch)
	}
}
