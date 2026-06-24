// Package worker provides a generic bounded worker pool.
package worker

import (
	"context"
	"errors"
	"sync"
)

// ErrClosed is returned when submitting to a stopped pool.
var ErrClosed = errors.New("worker: pool is closed")

// Task is any unit of work returning a value or an error.
type Task[T any] func(ctx context.Context) (T, error)

// Pool runs Tasks across a fixed number of goroutines.
type Pool[T any] struct {
	mu      sync.Mutex
	closed  bool
	jobs    chan Task[T]
	results chan result[T]
	wg      sync.WaitGroup
}

type result[T any] struct {
	value T
	err   error
}

func New[T any](workers, queue int) *Pool[T] {
	p := &Pool[T]{
		jobs:    make(chan Task[T], queue),
		results: make(chan result[T], queue),
	}
	for i := 0; i < workers; i++ {
		p.wg.Add(1)
		go p.loop()
	}
	return p
}

func (p *Pool[T]) loop() {
	defer p.wg.Done()
	for job := range p.jobs {
		v, err := job(context.Background())
		p.results <- result[T]{value: v, err: err}
	}
}

func (p *Pool[T]) Submit(t Task[T]) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return ErrClosed
	}
	p.jobs <- t
	return nil
}

func (p *Pool[T]) Close() {
	p.mu.Lock()
	if !p.closed {
		p.closed = true
		close(p.jobs)
	}
	p.mu.Unlock()
	p.wg.Wait()
	close(p.results)
}
