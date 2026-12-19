package main

import (
	"fmt"
	"os/exec"
	"sort"
	"strconv"
	"strings"
)

// Tmux talks to one tmux server via the tmux CLI.
type Tmux struct {
	args []string // server selection, e.g. ["-L","inner"]
}

func (t *Tmux) run(a ...string) (string, error) {
	cmd := exec.Command("tmux", append(append([]string{}, t.args...), a...)...)
	out, err := cmd.Output()
	return strings.TrimRight(string(out), "\n"), err
}

type Session struct {
	Name     string
	Attached bool
}

type Window struct {
	Session string
	Index   int
	Name    string
	Active  bool
}

type Pane struct {
	ID      string
	Session string
	Window  int
	Index   int
	Cmd     string
	Active  bool
}

// State is a snapshot of the server.
type State struct {
	Sessions []Session
	Windows  []Window // all windows
	Panes    []Pane   // all panes
	Client   string   // controlled client tty ("" when none attached)
	CurSess  string   // session shown by that client
	CurWin   int      // active window of CurSess
}

// Printable on purpose: newer tmux escapes control characters in -F output.
const sep = "<|>"

// Snapshot reads the server state. ttys, when non-empty, restricts which client
// may be steered to those whose tty is in the set (the ttys of the outer panes
// next to this sidebar). That is how we find OUR inner client when other
// terminals are attached to the same inner server. When empty (standalone
// sidebar), the most recently active client is used.
func (t *Tmux) Snapshot(ttys map[string]bool) (*State, error) {
	st := &State{CurWin: -1}
	out, err := t.run("list-sessions", "-F", "#{session_name}"+sep+"#{session_attached}")
	if err != nil {
		return nil, fmt.Errorf("no tmux server reachable")
	}
	for _, l := range lines(out) {
		f := strings.Split(l, sep)
		if len(f) < 2 {
			continue
		}
		n, _ := strconv.Atoi(f[1])
		st.Sessions = append(st.Sessions, Session{f[0], n > 0})
	}
	out, _ = t.run("list-windows", "-a", "-F", "#{session_name}"+sep+"#{window_index}"+sep+"#{window_name}"+sep+"#{window_active}")
	for _, l := range lines(out) {
		f := strings.Split(l, sep)
		if len(f) < 4 {
			continue
		}
		i, _ := strconv.Atoi(f[1])
		st.Windows = append(st.Windows, Window{f[0], i, f[2], f[3] == "1"})
	}
	out, _ = t.run("list-panes", "-a", "-F", "#{pane_id}"+sep+"#{session_name}"+sep+"#{window_index}"+sep+"#{pane_index}"+sep+"#{pane_current_command}"+sep+"#{pane_active}")
	for _, l := range lines(out) {
		f := strings.Split(l, sep)
		if len(f) < 6 {
			continue
		}
		w, _ := strconv.Atoi(f[2])
		i, _ := strconv.Atoi(f[3])
		st.Panes = append(st.Panes, Pane{f[0], f[1], w, i, f[4], f[5] == "1"})
	}
	// Controlled client: ours if identifiable, else the most recently active one.
	out, _ = t.run("list-clients", "-F", "#{client_activity}"+sep+"#{client_tty}"+sep+"#{client_session}")
	best := int64(-1)
	for _, l := range lines(out) {
		f := strings.Split(l, sep)
		if len(f) < 3 {
			continue
		}
		if len(ttys) > 0 && !ttys[f[1]] {
			continue
		}
		a, _ := strconv.ParseInt(f[0], 10, 64)
		if a > best {
			best, st.Client, st.CurSess = a, f[1], f[2]
		}
	}
	if st.Client == "" && len(st.Sessions) > 0 {
		st.CurSess = st.Sessions[0].Name // no client: show first session
	}
	for _, w := range st.Windows {
		if w.Session == st.CurSess && w.Active {
			st.CurWin = w.Index
		}
	}
	sort.SliceStable(st.Windows, func(i, j int) bool { return st.Windows[i].Index < st.Windows[j].Index })
	sort.SliceStable(st.Panes, func(i, j int) bool { return st.Panes[i].Index < st.Panes[j].Index })
	return st, nil
}

func lines(s string) []string {
	if s == "" {
		return nil
	}
	return strings.Split(s, "\n")
}

// target quoting: session names may contain odd characters; "=" forces exact match.
func sessTarget(s string) string { return "=" + s }
func winTarget(s string, w int) string {
	return fmt.Sprintf("=%s:%d", s, w)
}

func (t *Tmux) switchSession(st *State, s string) {
	if st.Client != "" {
		t.run("switch-client", "-c", st.Client, "-t", sessTarget(s))
	}
}

func (t *Tmux) selectWindow(st *State, s string, w int) {
	t.run("select-window", "-t", winTarget(s, w))
	t.switchSession(st, s)
}

func (t *Tmux) selectPane(st *State, p Pane) {
	t.run("select-window", "-t", winTarget(p.Session, p.Window))
	t.run("select-pane", "-t", p.ID)
	t.switchSession(st, p.Session)
}
