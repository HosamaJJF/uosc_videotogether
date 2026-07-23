package vt

import (
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"time"
)

const (
	MethodJoinRoom     = "/room/join"
	MethodUpdateRoom   = "/room/update"
	MethodUpdateMember = "/room/update_member"
	MethodTimestamp    = "replay_timestamp"
	MethodSendText     = "send_txtmsg"
)

type Request struct {
	Method string `json:"method"`
	Data   any    `json:"data"`
}

type Response struct {
	Method       string          `json:"method"`
	Data         json.RawMessage `json:"data"`
	ErrorMessage string          `json:"errorMessage"`
}

type Playback struct {
	PlaybackRate float64 `json:"playbackRate"`
	CurrentTime  float64 `json:"currentTime"`
	Paused       bool    `json:"paused"`
	URL          string  `json:"url"`
	Duration     float64 `json:"duration"`
	VideoTitle   string  `json:"videoTitle"`
	M3U8URL      string  `json:"m3u8Url"`
}

type Room struct {
	Name                  string  `json:"name"`
	LastUpdateClientTime  float64 `json:"lastUpdateClientTime"`
	LastUpdateServerTime  float64 `json:"lastUpdateServerTime"`
	PlaybackRate          float64 `json:"playbackRate"`
	CurrentTime           float64 `json:"currentTime"`
	Paused                bool    `json:"paused"`
	URL                   string  `json:"url"`
	Duration              float64 `json:"duration"`
	Public                bool    `json:"public"`
	Protected             bool    `json:"protected"`
	VideoTitle            string  `json:"videoTitle"`
	BackgroundURL         string  `json:"backgroundUrl"`
	M3U8URL               string  `json:"m3u8Url"`
	UUID                  string  `json:"uuid"`
	WaitForLoading        bool    `json:"waitForLoadding"`
	BeginLoadingTimestamp float64 `json:"beginLoaddingTimestamp"`
	MemberCount           int     `json:"memberCount"`
	Timestamp             float64 `json:"timestamp"`
}

type JoinRoom struct {
	Name     string `json:"name"`
	Password string `json:"password"`
}

type UpdateRoom struct {
	Name                 string  `json:"name"`
	Password             string  `json:"password"`
	TempUser             string  `json:"tempUser"`
	PlaybackRate         float64 `json:"playbackRate"`
	CurrentTime          float64 `json:"currentTime"`
	Paused               bool    `json:"paused"`
	URL                  string  `json:"url"`
	LastUpdateClientTime float64 `json:"lastUpdateClientTime"`
	Duration             float64 `json:"duration"`
	Protected            bool    `json:"protected"`
	VideoTitle           string  `json:"videoTitle"`
	SendLocalTimestamp   float64 `json:"sendLocalTimestamp"`
	M3U8URL              string  `json:"m3u8Url"`
}

type UpdateMember struct {
	RoomName           string  `json:"roomName"`
	Password           string  `json:"password"`
	SendLocalTimestamp float64 `json:"sendLocalTimestamp"`
	UserID             string  `json:"userId"`
	IsLoading          bool    `json:"isLoadding"`
	CurrentURL         string  `json:"currentUrl"`
}

type TextMessage struct {
	Message  string `json:"msg"`
	ID       string `json:"id"`
	VoiceID  string `json:"voiceId"`
	AudioURL string `json:"audioUrl,omitempty"`
}

type TimestampResponse struct {
	SendLocalTimestamp     float64 `json:"sendLocalTimestamp"`
	ReceiveServerTimestamp float64 `json:"receiveServerTimestamp"`
	SendServerTimestamp    float64 `json:"sendServerTimestamp"`
}

func Now() float64 {
	return float64(time.Now().UnixMilli()) / 1000
}

func NewHostUpdate(room, password, userID string, protected bool, playback Playback) Request {
	now := Now()
	return Request{Method: MethodUpdateRoom, Data: UpdateRoom{
		Name: room, Password: password, TempUser: userID,
		PlaybackRate: playback.PlaybackRate, CurrentTime: playback.CurrentTime,
		Paused: playback.Paused, URL: playback.URL, Duration: playback.Duration,
		VideoTitle: playback.VideoTitle, M3U8URL: playback.M3U8URL,
		LastUpdateClientTime: now, SendLocalTimestamp: now, Protected: protected,
	}}
}

func NewJoin(room, password string) Request {
	return Request{Method: MethodJoinRoom, Data: JoinRoom{Name: room, Password: password}}
}

func NewMemberUpdate(room, password, userID, currentURL string, loading bool) Request {
	return Request{Method: MethodUpdateMember, Data: UpdateMember{
		RoomName: room, Password: password, UserID: userID,
		CurrentURL: currentURL, IsLoading: loading, SendLocalTimestamp: Now(),
	}}
}

func NewTextMessage(id, message string) Request {
	return Request{Method: MethodSendText, Data: TextMessage{ID: id, Message: message}}
}

func WebSocketURL(server, language string) (string, error) {
	server = strings.TrimSpace(server)
	if server == "" {
		return "", errors.New("server URL is required")
	}
	u, err := url.Parse(server)
	if err != nil {
		return "", err
	}
	switch u.Scheme {
	case "https":
		u.Scheme = "wss"
	case "http":
		u.Scheme = "ws"
	case "ws", "wss":
	default:
		return "", errors.New("server URL must use http, https, ws, or wss")
	}
	if u.Host == "" {
		return "", errors.New("server URL has no host")
	}
	u.Path = strings.TrimRight(u.Path, "/") + "/ws"
	query := u.Query()
	if language != "" {
		query.Set("language", language)
	}
	u.RawQuery = query.Encode()
	return u.String(), nil
}
