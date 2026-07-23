package vt

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

type EventSink interface {
	Emit(eventType string, data any)
}

type SessionConfig struct {
	Server    string  `json:"server"`
	Language  string  `json:"language"`
	Role      string  `json:"role"`
	Room      string  `json:"room"`
	Password  string  `json:"-"`
	UserID    string  `json:"userId"`
	Protected bool    `json:"protected"`
	Bootstrap Request `json:"-"`
}

type SessionStatus struct {
	Running     bool    `json:"running"`
	Connected   bool    `json:"connected"`
	Endpoint    string  `json:"endpoint,omitempty"`
	Role        string  `json:"role,omitempty"`
	Room        string  `json:"room,omitempty"`
	UserID      string  `json:"userId,omitempty"`
	LastError   string  `json:"lastError,omitempty"`
	ClockOffset float64 `json:"clockOffset"`
}

type RoomEvent struct {
	Method      string  `json:"method"`
	Room        Room    `json:"room"`
	ClockOffset float64 `json:"clockOffset"`
	TargetTime  float64 `json:"targetTime"`
}

type Session struct {
	mu         sync.RWMutex
	sink       EventSink
	cancel     context.CancelFunc
	outbound   chan []byte
	bootstrap  []byte
	status     SessionStatus
	generation uint64
}

func NewSession(sink EventSink) *Session {
	return &Session{sink: sink}
}

func (s *Session) Start(parent context.Context, cfg SessionConfig) error {
	endpoint, err := WebSocketURL(cfg.Server, cfg.Language)
	if err != nil {
		return err
	}
	if cfg.Role != "host" && cfg.Role != "member" {
		return errors.New("role must be host or member")
	}
	if cfg.Room == "" {
		return errors.New("room name is required")
	}
	bootstrap, err := json.Marshal(cfg.Bootstrap)
	if err != nil {
		return err
	}

	s.Stop()
	ctx, cancel := context.WithCancel(parent)
	outbound := make(chan []byte, 64)
	s.mu.Lock()
	s.generation++
	generation := s.generation
	s.cancel = cancel
	s.outbound = outbound
	s.bootstrap = bootstrap
	s.status = SessionStatus{
		Running: true, Endpoint: endpoint, Role: cfg.Role,
		Room: cfg.Room, UserID: cfg.UserID,
	}
	s.mu.Unlock()
	s.sink.Emit("session", s.Status())
	go s.run(ctx, generation, endpoint, outbound)
	return nil
}

func (s *Session) Stop() {
	s.mu.Lock()
	s.generation++
	cancel := s.cancel
	s.cancel = nil
	s.outbound = nil
	s.bootstrap = nil
	wasRunning := s.status.Running
	s.status.Running = false
	s.status.Connected = false
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if wasRunning && s.sink != nil {
		s.sink.Emit("session", s.Status())
	}
}

func (s *Session) Status() SessionStatus {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.status
}

func (s *Session) Send(req Request, remember bool) error {
	payload, err := json.Marshal(req)
	if err != nil {
		return err
	}
	s.mu.Lock()
	if remember {
		s.bootstrap = append([]byte(nil), payload...)
	}
	outbound := s.outbound
	running := s.status.Running
	s.mu.Unlock()
	if !running || outbound == nil {
		return errors.New("no active session")
	}
	select {
	case outbound <- payload:
		return nil
	default:
		return errors.New("outbound queue is full")
	}
}

func (s *Session) run(ctx context.Context, generation uint64, endpoint string, outbound <-chan []byte) {
	backoff := time.Second
	for {
		if ctx.Err() != nil {
			return
		}
		s.setConnectionState(generation, false, "")
		conn, response, err := websocket.DefaultDialer.DialContext(ctx, endpoint, http.Header{
			"User-Agent": []string{"uosc_videotogether/0.1"},
		})
		if response != nil && response.Body != nil {
			response.Body.Close()
		}
		if err != nil {
			s.setConnectionState(generation, false, err.Error())
			s.sink.Emit("connection_error", map[string]any{"message": err.Error(), "retryIn": backoff.Seconds()})
			if !waitContext(ctx, backoff) {
				return
			}
			backoff = minDuration(backoff*2, 30*time.Second)
			continue
		}

		backoff = time.Second
		s.setConnectionState(generation, true, "")
		s.sink.Emit("connected", s.Status())
		if bootstrap := s.currentBootstrap(generation); len(bootstrap) > 0 {
			if err := writeText(conn, bootstrap); err != nil {
				conn.Close()
				s.setConnectionState(generation, false, err.Error())
				continue
			}
		}
		err = s.runConnected(ctx, generation, conn, outbound)
		conn.Close()
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			s.setConnectionState(generation, false, err.Error())
			s.sink.Emit("disconnected", map[string]string{"message": err.Error()})
		}
	}
}

func (s *Session) runConnected(ctx context.Context, generation uint64, conn *websocket.Conn, outbound <-chan []byte) error {
	readErr := make(chan error, 1)
	conn.SetReadLimit(512 * 1024)
	_ = conn.SetReadDeadline(time.Now().Add(70 * time.Second))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(70 * time.Second))
	})
	go func() {
		for {
			_, payload, err := conn.ReadMessage()
			if err != nil {
				readErr <- err
				return
			}
			s.handlePayload(generation, payload)
		}
	}()

	ping := time.NewTicker(25 * time.Second)
	defer ping.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case err := <-readErr:
			return err
		case payload := <-outbound:
			if err := writeText(conn, payload); err != nil {
				return err
			}
		case <-ping.C:
			if err := conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(10*time.Second)); err != nil {
				return err
			}
		}
	}
}

func (s *Session) handlePayload(generation uint64, payload []byte) {
	if !s.isCurrent(generation) {
		return
	}
	for _, line := range bytes.Split(payload, []byte{'\n'}) {
		line = bytes.TrimSpace(line)
		if len(line) == 0 {
			continue
		}
		var response Response
		if err := json.Unmarshal(line, &response); err != nil {
			s.sink.Emit("protocol_error", map[string]string{"message": err.Error()})
			continue
		}
		if response.ErrorMessage != "" {
			s.setLastError(generation, response.ErrorMessage)
			s.sink.Emit("server_error", map[string]string{"method": response.Method, "message": response.ErrorMessage})
			continue
		}
		s.setLastError(generation, "")
		switch response.Method {
		case MethodJoinRoom, MethodUpdateRoom, MethodUpdateMember:
			var room Room
			if err := json.Unmarshal(response.Data, &room); err != nil {
				s.sink.Emit("protocol_error", map[string]string{"method": response.Method, "message": err.Error()})
				continue
			}
			if room.Timestamp > 0 && s.Status().ClockOffset == 0 {
				s.setClockOffset(generation, room.Timestamp-Now())
			}
			offset := s.Status().ClockOffset
			targetTime := room.CurrentTime
			if !room.Paused && room.LastUpdateServerTime > 0 {
				targetTime += (Now() + offset - room.LastUpdateServerTime) * room.PlaybackRate
			}
			if room.Duration > 0 {
				targetTime = math.Max(0, math.Min(targetTime, room.Duration))
			}
			s.sink.Emit("room", RoomEvent{
				Method: response.Method, Room: room, ClockOffset: offset, TargetTime: targetTime,
			})
		case MethodTimestamp:
			var timestamp TimestampResponse
			if err := json.Unmarshal(response.Data, &timestamp); err != nil {
				s.sink.Emit("protocol_error", map[string]string{"method": response.Method, "message": err.Error()})
				continue
			}
			localReceive := Now()
			offset := (timestamp.ReceiveServerTimestamp + timestamp.SendServerTimestamp - timestamp.SendLocalTimestamp - localReceive) / 2
			if !math.IsNaN(offset) && !math.IsInf(offset, 0) {
				s.setClockOffset(generation, offset)
			}
			s.sink.Emit("clock", map[string]float64{"offset": offset})
		case MethodSendText:
			var message TextMessage
			if err := json.Unmarshal(response.Data, &message); err != nil {
				s.sink.Emit("protocol_error", map[string]string{"method": response.Method, "message": err.Error()})
				continue
			}
			s.sink.Emit("chat", message)
		default:
			var data any
			_ = json.Unmarshal(response.Data, &data)
			s.sink.Emit("protocol", map[string]any{"method": response.Method, "data": data})
		}
	}
}

func (s *Session) currentBootstrap(generation uint64) []byte {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.generation != generation {
		return nil
	}
	return append([]byte(nil), s.bootstrap...)
}

func (s *Session) isCurrent(generation uint64) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.generation == generation
}

func (s *Session) setConnectionState(generation uint64, connected bool, lastError string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.generation != generation {
		return
	}
	s.status.Connected = connected
	if connected {
		s.status.LastError = ""
	} else if lastError != "" {
		s.status.LastError = lastError
	}
}

func (s *Session) setLastError(generation uint64, message string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.generation != generation {
		return
	}
	s.status.LastError = message
}

func (s *Session) setClockOffset(generation uint64, offset float64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.generation != generation {
		return
	}
	s.status.ClockOffset = offset
}

func writeText(conn *websocket.Conn, payload []byte) error {
	_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	return conn.WriteMessage(websocket.TextMessage, payload)
}

func waitContext(ctx context.Context, duration time.Duration) bool {
	timer := time.NewTimer(duration)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}

func minDuration(a, b time.Duration) time.Duration {
	if a < b {
		return a
	}
	return b
}
