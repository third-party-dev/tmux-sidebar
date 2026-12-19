package main

import (
	"flag"
	"fmt"
	"os"
	"strconv"
	"strings"
)

var (
	noAutoSize bool
	fixedWidth = 12
)

// sizeFlags registers --width (the sidebar's fixed width) and
// --no-auto-size (env: TMUXSB_WIDTH, TMUXSB_NO_AUTO_SIZE).
func sizeFlags(fs *flag.FlagSet) *int {
	fs.BoolVar(&noAutoSize, "no-auto-size", envBool("NO_AUTO_SIZE", false), "do not resize the sidebar pane automatically")
	return fs.Int("width", envInt("WIDTH", 12), "fixed sidebar width in columns (kept when the terminal is resized, unless --no-auto-size)")
}

// sidebarWidth is the width the sidebar should have in a window of ww columns:
// the configured fixed width, except that very narrow windows cap it at a quarter
// of the window.
func sidebarWidth(fixed, ww int) int {
	w := ww / 4
	if w > fixed {
		w = fixed
	}
	if w < 1 {
		w = 1
	}
	return w
}

// tagSelf marks this process's outer pane as a sidebar, so resize-pane finds it.
func tagSelf() {
	if p := os.Getenv("TMUX_PANE"); p != "" {
		outTm.run("set-option", "-p", "-t", p, "@tmux_sidebar", "1")
	}
}

// autoSize resizes this process's own outer pane to sidebarWidth.
func autoSize() {
	p := os.Getenv("TMUX_PANE")
	if p == "" {
		return
	}
	out, err := outTm.run("display-message", "-p", "-t", p, "#{window_width}"+sep+"#{pane_width}")
	if err != nil {
		return
	}
	f := strings.Split(out, sep)
	if len(f) != 2 {
		return
	}
	ww, _ := strconv.Atoi(f[0])
	pw, _ := strconv.Atoi(f[1])
	if want := sidebarWidth(fixedWidth, ww); want != pw {
		outTm.run("resize-pane", "-t", p, "-x", strconv.Itoa(want))
	}
}

// runResizePane implements the resize-pane subcommand: resize every sidebar
// pane in the outer tmux to its computed width.
func runResizePane(argv []string) {
	fs := flag.NewFlagSet("resize-pane", flag.ExitOnError)
	fs.Usage = usage
	outer := fs.String("outer", envStr("OUTER", "mgmt"), "outer tmux socket name or path")
	width := sizeFlags(fs)
	fs.Parse(argv)
	if *width < 1 {
		fmt.Fprintln(os.Stderr, "tmux-sidebar resize-pane: --width must be positive")
		os.Exit(2)
	}
	t := &Tmux{args: sockArgs(*outer)}
	out, err := t.run("list-panes", "-a", "-F",
		"#{pane_id}"+sep+"#{window_width}"+sep+"#{pane_width}"+sep+"#{@tmux_sidebar}")
	if err != nil {
		fmt.Fprintln(os.Stderr, "tmux-sidebar resize-pane: no tmux server reachable on the outer socket")
		os.Exit(1)
	}
	n := 0
	for _, l := range lines(out) {
		f := strings.Split(l, sep)
		if len(f) != 4 || f[3] != "1" {
			continue
		}
		n++
		ww, _ := strconv.Atoi(f[1])
		pw, _ := strconv.Atoi(f[2])
		want := sidebarWidth(*width, ww)
		if want != pw {
			t.run("resize-pane", "-t", f[0], "-x", strconv.Itoa(want))
		}
		fmt.Printf("%s: %d -> %d columns\n", f[0], pw, want)
	}
	if n == 0 {
		fmt.Fprintln(os.Stderr, "tmux-sidebar resize-pane: no sidebar pane found in the outer server (a running sidebar tags its pane)")
		os.Exit(1)
	}
}
