package vt

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type capturedEvent struct {
	typeName string
	data     any
}

type channelSink struct {
	events chan capturedEvent
}

func (s *channelSink) Emit(eventType string, data any) {
	select {
	case s.events <- capturedEvent{typeName: eventType, data: data}:
	default:
	}
}

func TestMemberSessionJoinsAndDecodesRoom(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	requestReceived := make(chan Request, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/ws" || r.URL.Query().Get("language") != "zh-cn" {
			t.Errorf("unexpected websocket request: %s", r.URL.String())
		}
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Errorf("upgrade failed: %v", err)
			return
		}
		defer conn.Close()
		var raw struct {
			Method string          `json:"method"`
			Data   json.RawMessage `json:"data"`
		}
		if err := conn.ReadJSON(&raw); err != nil {
			t.Errorf("read join: %v", err)
			return
		}
		requestReceived <- Request{Method: raw.Method, Data: raw.Data}
		if err := conn.WriteJSON(map[string]any{
			"method": MethodJoinRoom,
			"data": map[string]any{
				"name": "test-room", "paused": true, "currentTime": 12.5,
				"playbackRate": 1, "duration": 100, "timestamp": Now(),
			},
		}); err != nil {
			t.Errorf("write room: %v", err)
			return
		}
		_, _, _ = conn.ReadMessage()
	}))
	defer server.Close()

	sink := &channelSink{events: make(chan capturedEvent, 16)}
	session := NewSession(sink)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := session.Start(ctx, SessionConfig{
		Server: server.URL, Language: "zh-cn", Role: "member",
		Room: "test-room", UserID: "member-id", Bootstrap: NewJoin("test-room", ""),
	}); err != nil {
		t.Fatal(err)
	}
	defer session.Stop()

	select {
	case request := <-requestReceived:
		if request.Method != MethodJoinRoom {
			t.Fatalf("unexpected method %q", request.Method)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for join request")
	}

	deadline := time.After(2 * time.Second)
	for {
		select {
		case event := <-sink.events:
			if event.typeName == "room" {
				roomEvent, ok := event.data.(RoomEvent)
				if !ok || roomEvent.Room.Name != "test-room" || roomEvent.TargetTime != 12.5 {
					t.Fatalf("unexpected room event: %#v", event.data)
				}
				return
			}
		case <-deadline:
			t.Fatal("timed out waiting for room event")
		}
	}
}
