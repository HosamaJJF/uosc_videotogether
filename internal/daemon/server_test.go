package daemon

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestLocalControlPlaneLifecycle(t *testing.T) {
	runtimeFile := filepath.Join(t.TempDir(), "runtime.json")
	server, err := NewServer(runtimeFile)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- server.Run(ctx) }()

	deadline := time.Now().Add(2 * time.Second)
	for {
		if _, err := os.Stat(runtimeFile); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("runtime descriptor was not created")
		}
		time.Sleep(10 * time.Millisecond)
	}

	requestCtx, requestCancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer requestCancel()
	status, err := GetStatus(requestCtx, runtimeFile)
	if err != nil {
		t.Fatal(err)
	}
	if status.Version != RuntimeVersion || status.PID == 0 {
		t.Fatalf("unexpected status: %#v", status)
	}
	if _, err := SendCommand(requestCtx, runtimeFile, Command{Action: "status"}); err != nil {
		t.Fatal(err)
	}
	batch, err := WaitEvents(requestCtx, runtimeFile, 0, 100*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	if len(batch.Events) == 0 || batch.Events[0].Type != "ready" {
		t.Fatalf("unexpected initial events: %#v", batch)
	}
	if err := Shutdown(requestCtx, runtimeFile); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("server did not stop")
	}
	if _, err := os.Stat(runtimeFile); !os.IsNotExist(err) {
		t.Fatalf("runtime descriptor was not removed: %v", err)
	}
}
