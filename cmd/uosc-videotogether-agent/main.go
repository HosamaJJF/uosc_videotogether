package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/HosamaJJF/uosc_videotogether/internal/daemon"
)

const version = "1.0.0"

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return errors.New("expected serve, command, events, status, shutdown, or version")
	}
	switch args[0] {
	case "version", "--version", "-version":
		fmt.Println(version)
		return nil
	case "serve":
		return serve(args[1:])
	case "command":
		return command(args[1:])
	case "events":
		return events(args[1:])
	case "status":
		return status(args[1:])
	case "shutdown":
		return shutdown(args[1:])
	default:
		return fmt.Errorf("unknown command %q", args[0])
	}
}

func serve(args []string) error {
	set := flag.NewFlagSet("serve", flag.ContinueOnError)
	runtimeFile := set.String("runtime", "", "path to the runtime descriptor")
	if err := set.Parse(args); err != nil {
		return err
	}
	server, err := daemon.NewServer(*runtimeFile)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return server.Run(ctx)
}

func command(args []string) error {
	set := flag.NewFlagSet("command", flag.ContinueOnError)
	runtimeFile := set.String("runtime", "", "path to the runtime descriptor")
	commandJSON := set.String("json", "", "command JSON")
	if err := set.Parse(args); err != nil {
		return err
	}
	var request daemon.Command
	if err := json.Unmarshal([]byte(*commandJSON), &request); err != nil {
		return fmt.Errorf("invalid --json value: %w", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	response, err := daemon.SendCommand(ctx, *runtimeFile, request)
	if err != nil {
		return err
	}
	fmt.Println(string(response))
	return nil
}

func events(args []string) error {
	set := flag.NewFlagSet("events", flag.ContinueOnError)
	runtimeFile := set.String("runtime", "", "path to the runtime descriptor")
	after := set.Uint64("after", 0, "last received event ID")
	timeout := set.Duration("timeout", 25*time.Second, "long-poll timeout")
	if err := set.Parse(args); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), *timeout+5*time.Second)
	defer cancel()
	batch, err := daemon.WaitEvents(ctx, *runtimeFile, *after, *timeout)
	if err != nil {
		return err
	}
	return printJSON(batch)
}

func status(args []string) error {
	set := flag.NewFlagSet("status", flag.ContinueOnError)
	runtimeFile := set.String("runtime", "", "path to the runtime descriptor")
	if err := set.Parse(args); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	value, err := daemon.GetStatus(ctx, *runtimeFile)
	if err != nil {
		return err
	}
	return printJSON(value)
}

func shutdown(args []string) error {
	set := flag.NewFlagSet("shutdown", flag.ContinueOnError)
	runtimeFile := set.String("runtime", "", "path to the runtime descriptor")
	if err := set.Parse(args); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := daemon.Shutdown(ctx, *runtimeFile); err != nil {
		return err
	}
	fmt.Println(`{"ok":true}`)
	return nil
}

func printJSON(value any) error {
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetEscapeHTML(false)
	return encoder.Encode(value)
}
