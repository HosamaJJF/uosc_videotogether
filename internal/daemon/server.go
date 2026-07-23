package daemon

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/HosamaJJF/uosc_videotogether/internal/vt"
)

const RuntimeVersion = 1

type RuntimeDescriptor struct {
	Version int    `json:"version"`
	PID     int    `json:"pid"`
	BaseURL string `json:"baseUrl"`
	Token   string `json:"token"`
}

type Command struct {
	Action     string       `json:"action"`
	Server     string       `json:"server,omitempty"`
	Language   string       `json:"language,omitempty"`
	Room       string       `json:"room,omitempty"`
	Password   string       `json:"password,omitempty"`
	Protected  bool         `json:"protected,omitempty"`
	UserID     string       `json:"userId,omitempty"`
	Playback   *vt.Playback `json:"playback,omitempty"`
	Loading    bool         `json:"loading,omitempty"`
	CurrentURL string       `json:"currentUrl,omitempty"`
	Message    string       `json:"message,omitempty"`
	MessageID  string       `json:"messageId,omitempty"`
}

type ActiveSession struct {
	Server    string `json:"server,omitempty"`
	Language  string `json:"language,omitempty"`
	Role      string `json:"role,omitempty"`
	Room      string `json:"room,omitempty"`
	UserID    string `json:"userId,omitempty"`
	Protected bool   `json:"protected,omitempty"`
	Password  string `json:"-"`
}

type Status struct {
	Version int              `json:"version"`
	PID     int              `json:"pid"`
	Active  ActiveSession    `json:"active"`
	Session vt.SessionStatus `json:"session"`
}

type Server struct {
	mu          sync.RWMutex
	runtimeFile string
	token       string
	events      *EventStore
	session     *vt.Session
	active      ActiveSession
	ctx         context.Context
	shutdown    chan struct{}
	shutdownOne sync.Once
	httpServer  *http.Server
}

func NewServer(runtimeFile string) (*Server, error) {
	if strings.TrimSpace(runtimeFile) == "" {
		return nil, errors.New("runtime file is required")
	}
	token, err := randomID(32)
	if err != nil {
		return nil, err
	}
	events := NewEventStore()
	return &Server{
		runtimeFile: runtimeFile, token: token, events: events,
		session: vt.NewSession(events), shutdown: make(chan struct{}),
	}, nil
}

func (s *Server) Run(ctx context.Context) error {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()

	s.mu.Lock()
	s.ctx = ctx
	s.mu.Unlock()
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/health", s.handleHealth)
	mux.HandleFunc("/v1/status", s.authorize(s.handleStatus))
	mux.HandleFunc("/v1/command", s.authorize(s.handleCommand))
	mux.HandleFunc("/v1/events", s.authorize(s.handleEvents))
	mux.HandleFunc("/v1/shutdown", s.authorize(s.handleShutdown))
	s.httpServer = &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       35 * time.Second,
	}

	descriptor := RuntimeDescriptor{
		Version: RuntimeVersion, PID: os.Getpid(),
		BaseURL: "http://" + listener.Addr().String(), Token: s.token,
	}
	if err := writeRuntimeFile(s.runtimeFile, descriptor); err != nil {
		return err
	}
	defer os.Remove(s.runtimeFile)
	s.events.Emit("ready", map[string]any{"pid": descriptor.PID})

	serveErr := make(chan error, 1)
	go func() {
		err := s.httpServer.Serve(listener)
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			serveErr <- err
			return
		}
		serveErr <- nil
	}()

	select {
	case <-ctx.Done():
	case <-s.shutdown:
	case err := <-serveErr:
		if err != nil {
			return err
		}
	}

	s.session.Stop()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	return s.httpServer.Shutdown(shutdownCtx)
}

func (s *Server) Status() Status {
	s.mu.RLock()
	active := s.active
	s.mu.RUnlock()
	return Status{Version: RuntimeVersion, PID: os.Getpid(), Active: active, Session: s.session.Status()}
}

func (s *Server) authorize(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		provided := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if len(provided) != len(s.token) || subtle.ConstantTimeCompare([]byte(provided), []byte(s.token)) != 1 {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
			return
		}
		next(w, r)
	}
}

func (s *Server) handleHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "version": RuntimeVersion})
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	writeJSON(w, http.StatusOK, s.Status())
}

func (s *Server) handleCommand(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	defer r.Body.Close()
	var command Command
	decoder := json.NewDecoder(io.LimitReader(r.Body, 1024*1024))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&command); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid command: " + err.Error()})
		return
	}
	if err := s.execute(command); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "status": s.Status()})
}

func (s *Server) execute(command Command) error {
	s.mu.RLock()
	ctx := s.ctx
	active := s.active
	s.mu.RUnlock()
	if ctx == nil {
		return errors.New("agent is not ready")
	}

	switch command.Action {
	case "host":
		if command.Playback == nil {
			return errors.New("host requires playback state")
		}
		active, err := normalizeActive(command, "host")
		if err != nil {
			return err
		}
		bootstrap := vt.NewHostUpdate(active.Room, active.Password, active.UserID, active.Protected, *command.Playback)
		if err := s.session.Start(ctx, vt.SessionConfig{
			Server: active.Server, Language: active.Language, Role: active.Role,
			Room: active.Room, Password: active.Password, UserID: active.UserID,
			Protected: active.Protected, Bootstrap: bootstrap,
		}); err != nil {
			return err
		}
		s.setActive(active)
	case "join":
		active, err := normalizeActive(command, "member")
		if err != nil {
			return err
		}
		if err := s.session.Start(ctx, vt.SessionConfig{
			Server: active.Server, Language: active.Language, Role: active.Role,
			Room: active.Room, Password: active.Password, UserID: active.UserID,
			Bootstrap: vt.NewJoin(active.Room, active.Password),
		}); err != nil {
			return err
		}
		s.setActive(active)
	case "update":
		if active.Role != "host" || command.Playback == nil {
			return errors.New("update requires an active host session and playback state")
		}
		return s.session.Send(vt.NewHostUpdate(active.Room, active.Password, active.UserID, active.Protected, *command.Playback), true)
	case "member":
		if active.Role != "member" {
			return errors.New("member update requires an active member session")
		}
		return s.session.Send(vt.NewMemberUpdate(active.Room, active.Password, active.UserID, command.CurrentURL, command.Loading), false)
	case "chat":
		if active.Role == "" {
			return errors.New("chat requires an active session")
		}
		if strings.TrimSpace(command.Message) == "" {
			return errors.New("message is empty")
		}
		id := command.MessageID
		if id == "" {
			id = active.UserID
		}
		return s.session.Send(vt.NewTextMessage(id, command.Message), false)
	case "leave":
		s.session.Stop()
		s.setActive(ActiveSession{})
		s.events.Emit("left", nil)
	case "status":
		return nil
	default:
		return fmt.Errorf("unknown action %q", command.Action)
	}
	return nil
}

func normalizeActive(command Command, role string) (ActiveSession, error) {
	if strings.TrimSpace(command.Server) == "" {
		return ActiveSession{}, errors.New("server is required")
	}
	if strings.TrimSpace(command.Room) == "" {
		return ActiveSession{}, errors.New("room is required")
	}
	userID := strings.TrimSpace(command.UserID)
	if userID == "" {
		var err error
		userID, err = randomID(12)
		if err != nil {
			return ActiveSession{}, err
		}
	}
	language := command.Language
	if language == "" {
		language = "zh-cn"
	}
	return ActiveSession{
		Server: strings.TrimRight(command.Server, "/"), Language: language,
		Role: role, Room: command.Room, Password: command.Password,
		UserID: userID, Protected: command.Protected,
	}, nil
}

func (s *Server) setActive(active ActiveSession) {
	s.mu.Lock()
	s.active = active
	s.mu.Unlock()
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	after, _ := strconv.ParseUint(r.URL.Query().Get("after"), 10, 64)
	timeout := 25 * time.Second
	if raw := r.URL.Query().Get("timeout"); raw != "" {
		if parsed, err := time.ParseDuration(raw); err == nil {
			timeout = parsed
		}
	}
	if timeout < 0 {
		timeout = 0
	}
	if timeout > 30*time.Second {
		timeout = 30 * time.Second
	}
	ctx, cancel := context.WithTimeout(r.Context(), timeout)
	defer cancel()
	writeJSON(w, http.StatusOK, s.events.Wait(ctx, after))
}

func (s *Server) handleShutdown(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	s.shutdownOne.Do(func() { close(s.shutdown) })
}

func writeRuntimeFile(path string, descriptor RuntimeDescriptor) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	payload, err := json.Marshal(descriptor)
	if err != nil {
		return err
	}
	temporary := path + ".tmp"
	if err := os.WriteFile(temporary, append(payload, '\n'), 0o600); err != nil {
		return err
	}
	_ = os.Chmod(temporary, 0o600)
	if err := os.Rename(temporary, path); err != nil {
		_ = os.Remove(temporary)
		return err
	}
	return nil
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}

func randomID(bytesCount int) (string, error) {
	payload := make([]byte, bytesCount)
	if _, err := rand.Read(payload); err != nil {
		return "", err
	}
	return hex.EncodeToString(payload), nil
}
