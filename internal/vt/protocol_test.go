package vt

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestWebSocketURL(t *testing.T) {
	got, err := WebSocketURL("https://vt.example:5000/", "zh-cn")
	if err != nil {
		t.Fatal(err)
	}
	if got != "wss://vt.example:5000/ws?language=zh-cn" {
		t.Fatalf("unexpected URL %q", got)
	}
}

func TestHostUpdateUsesVideoTogetherFieldNames(t *testing.T) {
	req := NewHostUpdate("room", "secret", "user", true, Playback{
		PlaybackRate: 1.25, CurrentTime: 42, Paused: false,
		URL: "uosc-videotogether://movie", Duration: 120, VideoTitle: "Movie",
	})
	b, err := json.Marshal(req)
	if err != nil {
		t.Fatal(err)
	}
	text := string(b)
	for _, field := range []string{"\"method\":\"/room/update\"", "\"tempUser\"", "\"sendLocalTimestamp\"", "\"lastUpdateClientTime\""} {
		if !strings.Contains(text, field) {
			t.Fatalf("request is missing %s: %s", field, text)
		}
	}
}
