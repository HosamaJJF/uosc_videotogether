package daemon

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"time"
)

func LoadRuntime(path string) (RuntimeDescriptor, error) {
	var descriptor RuntimeDescriptor
	payload, err := os.ReadFile(path)
	if err != nil {
		return descriptor, err
	}
	if err := json.Unmarshal(payload, &descriptor); err != nil {
		return descriptor, err
	}
	if descriptor.Version != RuntimeVersion || descriptor.BaseURL == "" || descriptor.Token == "" {
		return descriptor, fmt.Errorf("unsupported or incomplete runtime descriptor")
	}
	return descriptor, nil
}

func SendCommand(ctx context.Context, runtimeFile string, command Command) (json.RawMessage, error) {
	payload, err := json.Marshal(command)
	if err != nil {
		return nil, err
	}
	return request(ctx, runtimeFile, http.MethodPost, "/v1/command", payload)
}

func WaitEvents(ctx context.Context, runtimeFile string, after uint64, timeout time.Duration) (EventBatch, error) {
	var batch EventBatch
	path := fmt.Sprintf("/v1/events?after=%d&timeout=%s", after, url.QueryEscape(timeout.String()))
	payload, err := request(ctx, runtimeFile, http.MethodGet, path, nil)
	if err != nil {
		return batch, err
	}
	err = json.Unmarshal(payload, &batch)
	return batch, err
}

func GetStatus(ctx context.Context, runtimeFile string) (Status, error) {
	var status Status
	payload, err := request(ctx, runtimeFile, http.MethodGet, "/v1/status", nil)
	if err != nil {
		return status, err
	}
	err = json.Unmarshal(payload, &status)
	return status, err
}

func Shutdown(ctx context.Context, runtimeFile string) error {
	_, err := request(ctx, runtimeFile, http.MethodPost, "/v1/shutdown", []byte("{}"))
	return err
}

func request(ctx context.Context, runtimeFile, method, path string, body []byte) (json.RawMessage, error) {
	descriptor, err := LoadRuntime(runtimeFile)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, method, descriptor.BaseURL+path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+descriptor.Token)
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	payload, err := io.ReadAll(io.LimitReader(resp.Body, 2*1024*1024))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		var response struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(payload, &response) == nil && response.Error != "" {
			return nil, fmt.Errorf("%s", response.Error)
		}
		return nil, fmt.Errorf("agent returned HTTP %d", resp.StatusCode)
	}
	return payload, nil
}
