package main

import (
	_ "embed"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
)

//go:embed conf/outer.tmux.conf
var defaultOuterConf []byte

const outerSession = "mgmt"

func tmuxCmd(sock []string, a ...string) *exec.Cmd {
	c := exec.Command("tmux", append(append([]string{}, sock...), a...)...)
	c.Stderr = os.Stderr
	return c
}

func die(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "tmux-sidebar start: "+format+"\n", a...)
	os.Exit(1)
}

// runStart builds (or re-attaches to) the management tmux.
func runStart(argv []string, restart bool) {
	fs := flag.NewFlagSet("start", flag.ExitOnError)
	fs.Usage = usage
	inner := fs.String("inner", envStr("INNER", "default"), "inner tmux socket name or path")
	outer := fs.String("outer", envStr("OUTER", "mgmt"), "outer tmux socket name or path")
	conf := fs.String("mgmt-config", envStr("MGMT_CONFIG", ""), "outer tmux config file (default: built-in)")
	width := sizeFlags(fs)
	sectionFlags(fs)
	fs.Parse(argv)
	if noSess && noWin && noPane {
		die("all sections disabled")
	}
	if *width < 1 {
		die("--width must be positive")
	}
	exe, err := os.Executable()
	if err != nil {
		die("%v", err)
	}
	tmuxBin, err := exec.LookPath("tmux")
	if err != nil {
		die("tmux not found in PATH")
	}
	in, out := sockArgs(*inner), sockArgs(*outer)
	if restart {
		// Killing the outer server from inside it would kill this process too.
		if sp, e := tmuxQuiet(out, "display-message", "-p", "#{socket_path}").Output(); e == nil {
			if cur := strings.SplitN(os.Getenv("TMUX"), ",", 2)[0]; cur != "" && cur == strings.TrimSpace(string(sp)) {
				die("run restart from outside the outer tmux (detach first: prefix d)")
			}
		}
		tmuxQuiet(out, "kill-server").Run() // fine if it was not running
	}
	os.Unsetenv("TMUX") // allow launching from inside another tmux
	target := "=" + outerSession

	attach := func() {
		args := append(append([]string{"tmux"}, out...), "attach", "-t", target)
		die("%v", syscall.Exec(tmuxBin, args, os.Environ()))
	}
	if tmuxQuiet(out, "has-session", "-t", target).Run() == nil {
		attach()
	}

	// Ensure the inner server has a session for the sidebar to show.
	if tmuxQuiet(in, "has-session").Run() != nil {
		if err := tmuxCmd(in, "new-session", "-d", "-s", "main").Run(); err != nil {
			die("cannot start inner tmux: %v", err)
		}
	}

	// Outer config: user's file, or the built-in copied to a temp file.
	cfg := *conf
	if cfg == "" {
		f, err := os.CreateTemp("", "tmuxsb-outer-*.conf")
		if err != nil {
			die("%v", err)
		}
		defer os.Remove(f.Name())
		f.Write(defaultOuterConf)
		f.Close()
		cfg = f.Name()
	} else if _, err := os.Stat(cfg); err != nil {
		die("%v", err)
	}

	// Create at the real terminal size so the width is not rescaled on attach.
	cols, rows := termSize(1)

	// Right pane: inner tmux (argv form, no shell; TMUX unset so it is not "nested").
	create := append(append([]string{"-f", cfg}, out...), "new-session", "-d", "-x", strconv.Itoa(cols), "-y", strconv.Itoa(rows), "-s", outerSession,
		"env", "-u", "TMUX", "tmux")
	create = append(create[:len(create):len(create)], append(in, "attach")...)
	if err := exec.Command("tmux", create...).Run(); err != nil {
		die("cannot create outer session: %v", err)
	}
	// Left pane: the sidebar.
	side := []string{exe, "sidebar", "--inner", *inner, "--outer", *outer}
	side = append(side, "--width", strconv.Itoa(*width))
	for _, p := range []struct {
		on bool
		f  string
	}{{noAutoSize, "--no-auto-size"}, {noSess, "--no-sessions"}, {noWin, "--no-windows"}, {noPane, "--no-panes"}} {
		if p.on {
			side = append(side, p.f)
		}
	}
	sp := append(append([]string{}, out...), "split-window", "-hb", "-l", strconv.Itoa(*width), "-t", target+":")
	if err := exec.Command("tmux", append(sp, side...)...).Run(); err != nil {
		die("cannot create sidebar pane: %v", err)
	}
	tmuxCmd(out, "select-pane", "-R", "-t", target+":").Run()
	// The server has read the config by now; the temp file can go.
	if *conf == "" {
		os.Remove(cfg)
	}
	attach()
}

// tmuxQuiet is tmuxCmd with stderr discarded, for existence probes.
func tmuxQuiet(sock []string, a ...string) *exec.Cmd {
	c := tmuxCmd(sock, a...)
	c.Stderr = nil
	return c
}
