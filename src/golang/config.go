package main

import (
	"os"
	"strconv"
	"strings"
)

// envStr returns $TMUXSB_<name> if set and non-empty, else def.
func envStr(name, def string) string {
	if v := os.Getenv("TMUXSB_" + name); v != "" {
		return v
	}
	return def
}

func envBool(name string, def bool) bool {
	if v := os.Getenv("TMUXSB_" + name); v != "" {
		if b, err := strconv.ParseBool(v); err == nil {
			return b
		}
	}
	return def
}

func envInt(name string, def int) int {
	if v := os.Getenv("TMUXSB_" + name); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

// sockArgs turns a socket name or path into tmux server-selection args.
func sockArgs(s string) []string {
	if strings.Contains(s, "/") {
		return []string{"-S", s}
	}
	return []string{"-L", s}
}
