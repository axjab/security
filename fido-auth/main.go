// Command fido-auth is the cancellable touch-only FIDO step for a PAM
// pam_exec rule. It is a Go port of the Python fido-auth, with the same
// behaviour; see docs/FLOW.md, step 5.
//
// It never validates a key itself. Authentication is delegated to pam_u2f
// in the separate fido-worker PAM service, run through pamtester in its own
// session, so it can be killed on Ctrl+C or a timeout. fido-auth exits 0
// only if pamtester exited 0; every other path exits 1.
//
// Only the standard library is used: nothing third-party runs during sudo.
package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"strconv"
	"syscall"
	"time"
	"unsafe"
)

// Paths can be changed only at link time (go build -ldflags -X), which the
// tests use to point at mocks. There is deliberately no environment or
// command-line override: this runs as root on every sudo.
var (
	pamtester   = "/usr/bin/pamtester"
	notice      = "/usr/local/libexec/fido-prompt"
	requireRoot = "true" // tests may link "false" to run unprivileged
	// Seconds to wait for a touch; tests link a shorter one.
	touchTimeoutSeconds = "30"
)

const (
	service      = "fido-worker"
	pollInterval = 50 * time.Millisecond
	ctrlC        = 0x03
)

var ttyPattern = regexp.MustCompile(`^/dev/(?:pts/[0-9]+|tty[0-9]+)$`)

// showNotice runs `fido-prompt MODE` for display only. A failing notice can
// never count as authentication, so its result is ignored.
func showNotice(mode string) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, notice, mode) // stdio: /dev/null
	_ = cmd.Run()
}

func ioctlTermios(fd uintptr, request uintptr, t *syscall.Termios) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, request, uintptr(unsafe.Pointer(t)))
	if errno != 0 {
		return errno
	}
	return nil
}

// waitReadable waits up to d for fd to become readable.
func waitReadable(fd int, d time.Duration) (bool, error) {
	var set syscall.FdSet
	set.Bits[fd/64] |= 1 << (uint(fd) % 64)
	tv := syscall.NsecToTimeval(d.Nanoseconds())
	n, err := syscall.Select(fd+1, &set, nil, nil, &tv)
	if errors.Is(err, syscall.EINTR) {
		return false, nil
	}
	return n > 0, err
}

// stopChild ends pamtester's whole process group: TERM, then KILL after
// half a second.
func stopChild(cmd *exec.Cmd, done <-chan error) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	pgid := -cmd.Process.Pid
	_ = syscall.Kill(pgid, syscall.SIGTERM)
	select {
	case <-done:
	case <-time.After(500 * time.Millisecond):
		_ = syscall.Kill(pgid, syscall.SIGKILL)
		<-done
	}
}

// authenticate returns the outcome: "accepted", "wrong", "skipped" or
// "error".
func authenticate(user, tty string, touchTimeout time.Duration, signals <-chan os.Signal) (outcome string) {
	outcome = "error"
	defer func() {
		if recover() != nil {
			outcome = "error"
		}
	}()

	f, err := os.OpenFile(tty, os.O_RDWR|syscall.O_NOCTTY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return "error"
	}
	defer f.Close()
	fd := f.Fd() // also puts f in blocking mode; reads are guarded by select

	var saved syscall.Termios
	if err := ioctlTermios(fd, syscall.TCGETS, &saved); err != nil {
		return "error"
	}
	raw := saved
	raw.Lflag &^= syscall.ICANON | syscall.ECHO | syscall.ISIG
	raw.Cc[syscall.VMIN] = 0
	raw.Cc[syscall.VTIME] = 0
	if err := ioctlTermios(fd, syscall.TCSETS, &raw); err != nil {
		return "error"
	}
	// Runs last among the defers: after the child is stopped, restore the
	// terminal; a failed restore turns any outcome into an error.
	defer func() {
		if ioctlTermios(fd, syscall.TCSETS, &saved) != nil {
			outcome = "error"
		}
	}()

	cmd := exec.Command(pamtester, "-I", "tty="+tty, service, user, "authenticate")
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true} // stdio: /dev/null
	if err := cmd.Start(); err != nil {
		return "error"
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	exited := false
	defer func() {
		if !exited {
			stopChild(cmd, done)
		}
	}()

	finish := func(err error) string {
		exited = true
		if err == nil {
			return "accepted"
		}
		return "wrong"
	}

	deadline := time.Now().Add(touchTimeout)
	// The touch prompt is shown only once the Ctrl+C watcher is armed.
	select {
	case err := <-done:
		return finish(err)
	default:
		showNotice("touch")
	}
	buf := make([]byte, 32)
	for {
		select {
		case err := <-done:
			return finish(err)
		case <-signals:
			return "skipped"
		default:
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return "skipped"
		}
		readable, err := waitReadable(int(fd), min(pollInterval, remaining))
		if err != nil {
			return "error"
		}
		if readable {
			n, err := syscall.Read(int(fd), buf)
			if err != nil && !errors.Is(err, syscall.EINTR) && !errors.Is(err, syscall.EAGAIN) {
				return "error"
			}
			if n > 0 && bytes.IndexByte(buf[:n], ctrlC) >= 0 {
				return "skipped"
			}
		}
	}
}

func run() int {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)

	user := os.Getenv("PAM_USER")
	tty := os.Getenv("PAM_TTY")
	if (requireRoot != "false" && os.Geteuid() != 0) || user == "" || !ttyPattern.MatchString(tty) {
		return 1
	}
	seconds, err := strconv.Atoi(touchTimeoutSeconds)
	if err != nil || seconds < 1 {
		return 1
	}

	outcome := authenticate(user, tty, time.Duration(seconds)*time.Second, signals)
	switch outcome {
	case "accepted", "wrong", "skipped":
		showNotice(outcome)
	}
	if outcome == "accepted" {
		return 0
	}
	return 1
}

func main() {
	os.Exit(run())
}
