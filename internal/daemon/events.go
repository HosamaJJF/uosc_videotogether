package daemon

import (
	"context"
	"sync"
	"time"
)

const maxStoredEvents = 256

type Event struct {
	ID        uint64  `json:"id"`
	Type      string  `json:"type"`
	Timestamp float64 `json:"timestamp"`
	Data      any     `json:"data,omitempty"`
}

type EventBatch struct {
	Events []Event `json:"events"`
	Next   uint64  `json:"next"`
}

type EventStore struct {
	mu     sync.Mutex
	nextID uint64
	events []Event
	notify chan struct{}
}

func NewEventStore() *EventStore {
	return &EventStore{notify: make(chan struct{})}
}

func (s *EventStore) Emit(eventType string, data any) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.nextID++
	s.events = append(s.events, Event{
		ID: s.nextID, Type: eventType,
		Timestamp: float64(time.Now().UnixMilli()) / 1000, Data: data,
	})
	if len(s.events) > maxStoredEvents {
		s.events = append([]Event(nil), s.events[len(s.events)-maxStoredEvents:]...)
	}
	close(s.notify)
	s.notify = make(chan struct{})
}

func (s *EventStore) Since(after uint64) EventBatch {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sinceLocked(after)
}

func (s *EventStore) Wait(ctx context.Context, after uint64) EventBatch {
	for {
		s.mu.Lock()
		batch := s.sinceLocked(after)
		if len(batch.Events) > 0 {
			s.mu.Unlock()
			return batch
		}
		notify := s.notify
		s.mu.Unlock()

		select {
		case <-ctx.Done():
			return s.Since(after)
		case <-notify:
		}
	}
}

func (s *EventStore) sinceLocked(after uint64) EventBatch {
	batch := EventBatch{Events: make([]Event, 0), Next: after}
	for _, event := range s.events {
		if event.ID > after {
			batch.Events = append(batch.Events, event)
			batch.Next = event.ID
		}
	}
	if s.nextID > batch.Next && len(batch.Events) == 0 {
		// The caller may be behind events already evicted from the ring buffer.
		batch.Next = s.nextID
	}
	return batch
}
