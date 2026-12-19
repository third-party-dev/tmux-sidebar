// tmux-sidebar: a mouse-driven vertical sidebar listing the sessions,
// windows and panes of a tmux server, and steering that server on click.
package main

import (
	"bufio"
	_ "embed"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"
)

type row struct {
	text   string
	active bool
	head   bool
	click  func()
}

var (
	noSess, noWin, noPane bool

	mu     sync.Mutex
	tm     *Tmux
	outTm  *Tmux // the management (outer) server; only queried for its prefix
	prefix string
	state  *State
	rows   []row
	errS   string
)

//go:embed VERSION
var versionFile string

// version is the single source of truth: the VERSION file at the repo root.
func version() string { return strings.TrimSpace(versionFile) }

func usage() {
	fmt.Fprintln(os.Stderr, `usage:
  tmux-sidebar version
  tmux-sidebar resize-pane [--outer SOCKET] [--width N]
  tmux-sidebar [sidebar] [--inner SOCKET] [--outer SOCKET] [--width N] [--no-auto-size] [--no-sessions] [--no-windows] [--no-panes]
  tmux-sidebar start|restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size]
                     [--no-sessions] [--no-windows] [--no-panes]

SOCKET is a tmux socket name (-L), or a socket path (-S) if it contains a slash.
Defaults: --inner default, --outer mgmt, --width 12.
--width is the sidebar's fixed width: unless --no-auto-size is given, the sidebar
keeps its pane at exactly that width as the terminal is resized (on very narrow terminals
it is capped at a quarter of the window). resize-pane does that once, for the sidebar
pane(s) of --outer.
Every option has an environment variable TMUXSB_<NAME> (e.g. TMUXSB_INNER,
TMUXSB_MGMT_CONFIG, TMUXSB_WIDTH, TMUXSB_NO_PANES). Precedence: flag > env > default.

sidebar (default) controls the --inner server; click a session/window/pane to
switch there; q or Ctrl-C quits.
restart kills the --outer server (the inner one is untouched), then does start.
start launches the management tmux (--outer): sidebar left, "tmux attach" to the
--inner server right. Without --mgmt-config the built-in outer config is used.`)
}

// sectionFlags registers the section-hiding flags (env: TMUXSB_NO_*).
func sectionFlags(fs *flag.FlagSet) {
	fs.BoolVar(&noSess, "no-sessions", envBool("NO_SESSIONS", false), "hide the SESSIONS section")
	fs.BoolVar(&noWin, "no-windows", envBool("NO_WINDOWS", false), "hide the WINDOWS section")
	fs.BoolVar(&noPane, "no-panes", envBool("NO_PANES", false), "hide the PANES section")
}

func main() {
	argv := os.Args[1:]
	if len(argv) > 0 && (argv[0] == "version" || argv[0] == "--version" || argv[0] == "-version") {
		fmt.Println("tmux-sidebar", version())
		return
	}
	if len(argv) > 0 && argv[0] == "start" {
		runStart(argv[1:], false)
		return
	}
	if len(argv) > 0 && argv[0] == "restart" {
		runStart(argv[1:], true)
		return
	}
	if len(argv) > 0 && argv[0] == "resize-pane" {
		runResizePane(argv[1:])
		return
	}
	if len(argv) > 0 && argv[0] == "sidebar" {
		argv = argv[1:]
	}
	fs := flag.NewFlagSet("tmux-sidebar", flag.ExitOnError)
	fs.Usage = usage
	inner := fs.String("inner", envStr("INNER", "default"), "inner tmux socket name or path")
	outer := fs.String("outer", envStr("OUTER", "mgmt"), "outer tmux socket name or path (for the prefix display)")
	width := sizeFlags(fs)
	sectionFlags(fs)
	fs.Parse(argv)
	if *width < 1 {
		fmt.Fprintln(os.Stderr, "tmux-sidebar: --width must be positive")
		os.Exit(2)
	}
	fixedWidth = *width
	if fs.NArg() == 1 { // legacy positional socket
		*inner = fs.Arg(0)
	}
	if noSess && noWin && noPane {
		fmt.Fprintln(os.Stderr, "tmux-sidebar: all sections disabled")
		os.Exit(2)
	}
	tm = &Tmux{args: sockArgs(*inner)}
	outTm = &Tmux{args: sockArgs(*outer)}

	// Never let the target be our own server by accident via $TMUX.
	os.Unsetenv("TMUX")

	restore, err := makeRaw(0)
	if err != nil {
		fmt.Fprintln(os.Stderr, "stdin is not a terminal:", err)
		os.Exit(1)
	}
	tagSelf()
	if !noAutoSize {
		autoSize()
	}
	out := bufio.NewWriter(os.Stdout)
	// alt screen, hide cursor, mouse (press/release + SGR coordinates)
	out.WriteString("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h")
	out.Flush()
	cleanup := func() {
		out.WriteString("\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[?1049l")
		out.Flush()
		restore()
	}
	defer cleanup()

	redraw := make(chan struct{}, 1)
	poke := func() {
		select {
		case redraw <- struct{}{}:
		default:
		}
	}
	quit := make(chan struct{})

	winch := make(chan os.Signal, 1)
	term := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	signal.Notify(term, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGINT)

	// poller
	go func() {
		for {
			s, e := tm.Snapshot(siblingTTYs())
			p, _ := outTm.run("show-options", "-gv", "prefix")
			mu.Lock()
			prefix = p
			if e != nil {
				state, errS = nil, e.Error()
			} else {
				state, errS = s, ""
			}
			mu.Unlock()
			poke()
			time.Sleep(400 * time.Millisecond)
		}
	}()
	go func() {
		for {
			select {
			case <-winch:
				if !noAutoSize {
					autoSize()
				}
				poke()
			case <-term:
				close(quit)
				return
			}
		}
	}()
	// input
	go func() {
		in := bufio.NewReader(os.Stdin)
		for {
			b, err := in.ReadByte()
			if err != nil {
				close(quit)
				return
			}
			switch {
			case b == 'q' || b == 3:
				close(quit)
				return
			case b == 0x1b:
				handleEscape(in, poke)
			}
		}
	}()

	for {
		select {
		case <-quit:
			return
		case <-redraw:
			draw(out)
		}
	}
}

// handleEscape parses an SGR mouse report: ESC [ < b ; x ; y (M|m)
func handleEscape(in *bufio.Reader, poke func()) {
	if b, _ := in.ReadByte(); b != '[' {
		return
	}
	var seq []byte
	for {
		b, err := in.ReadByte()
		if err != nil {
			return
		}
		seq = append(seq, b)
		if (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || b == '~' {
			break
		}
		if len(seq) > 32 {
			return
		}
	}
	s := string(seq)
	if len(s) < 2 || s[0] != '<' || s[len(s)-1] != 'M' { // press only
		return
	}
	f := strings.Split(s[1:len(s)-1], ";")
	if len(f) != 3 {
		return
	}
	btn, _ := strconv.Atoi(f[0])
	y, _ := strconv.Atoi(f[2])
	if btn != 0 { // left button only; ignores wheel/drag/other buttons
		return
	}
	mu.Lock()
	var fn func()
	if y >= 1 && y <= len(rows) {
		fn = rows[y-1].click
	}
	mu.Unlock()
	if fn != nil {
		fn()
		// The click also focused this sidebar pane in the outer tmux; hand
		// focus back to the work pane so the keyboard keeps going there.
		if p := os.Getenv("TMUX_PANE"); p != "" {
			outTm.run("select-pane", "-R", "-t", p)
		}
		poke()
	}
}

// siblingTTYs returns the ttys of all panes in this sidebar's outer window. The
// inner tmux client running in the work pane has exactly that pane's tty, which
// identifies it even when other terminals are attached to the same inner server.
func siblingTTYs() map[string]bool {
	p := os.Getenv("TMUX_PANE")
	if p == "" {
		return nil
	}
	out, err := outTm.run("list-panes", "-t", p, "-F", "#{pane_tty}")
	if err != nil {
		return nil
	}
	set := map[string]bool{}
	for _, l := range lines(out) {
		set[l] = true
	}
	return set
}

func build(width int) []row {
	var r []row
	if prefix != "" {
		r = append(r, row{text: "Prefix: " + prefix, head: true}, row{})
	}
	if state == nil {
		return append(r, row{text: "tmux server unreachable"}, row{text: errS})
	}
	st := state
	gap := func() {
		if len(r) > 0 {
			r = append(r, row{})
		}
	}
	if !noSess {
		r = append(r, row{text: "SESSIONS", head: true})
	}
	for _, s := range st.Sessions {
		if noSess {
			break
		}
		s := s
		r = append(r, row{text: " " + s.Name, active: s.Name == st.CurSess,
			click: func() { tm.switchSession(st, s.Name) }})
	}
	if !noWin {
		gap()
		r = append(r, row{text: "WINDOWS " + st.CurSess, head: true})
	}
	for _, w := range st.Windows {
		if noWin || w.Session != st.CurSess {
			continue
		}
		w := w
		r = append(r, row{text: fmt.Sprintf(" %d %s", w.Index, w.Name), active: w.Index == st.CurWin,
			click: func() { tm.selectWindow(st, w.Session, w.Index) }})
	}
	if !noPane {
		gap()
		r = append(r, row{text: "PANES", head: true})
	}
	for _, p := range st.Panes {
		if noPane || p.Session != st.CurSess || p.Window != st.CurWin {
			continue
		}
		p := p
		r = append(r, row{text: fmt.Sprintf(" %d %s", p.Index, p.Cmd), active: p.Active,
			click: func() { tm.selectPane(st, p) }})
	}
	return r
}

func fit(s string, w int) string {
	if utf8.RuneCountInString(s) > w {
		s = string([]rune(s)[:w])
	}
	return s + strings.Repeat(" ", w-utf8.RuneCountInString(s))
}

func draw(out *bufio.Writer) {
	w, h := termSize(1)
	mu.Lock()
	rows = build(w)
	rs := rows
	mu.Unlock()
	out.WriteString("\x1b[H")
	for i := 0; i < h; i++ {
		out.WriteString(fmt.Sprintf("\x1b[%d;1H", i+1))
		if i < len(rs) {
			r := rs[i]
			if r.active {
				r.text = "*" + r.text[1:]
			}
			switch {
			case r.head:
				out.WriteString("\x1b[1m" + fit(r.text, w) + "\x1b[0m")
			default:
				out.WriteString(fit(r.text, w))
			}
		} else {
			out.WriteString(strings.Repeat(" ", w))
		}
	}
	out.Flush()
}
