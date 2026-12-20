#!/usr/bin/env python3
"""Offline tests for tools/spin, the progress animation for slow steps.

Runs it on a real pseudo-terminal (animated) and on pipes (must be
transparent). No sudo, no key.
"""
import os
import pathlib
import pty
import select
import signal
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPIN = ROOT / 'tools' / 'spin'
BRAILLE = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
status = 0


def check(name, ok, detail=''):
    global status
    if ok:
        print('PASS', name)
    else:
        status = 1
        print('FAIL', name)
        for line in str(detail).splitlines():
            print('    ' + line)


def env(lang='C.UTF-8', **extra):
    e = {k: v for k, v in os.environ.items()
         if not k.startswith('LC_') and k not in ('LANG', 'NO_COLOR')}
    e.update(LANG=lang, TERM='xterm')
    e.update(extra)
    return e


def on_pty(cmd, lang='C.UTF-8', interrupt_after=None, timeout=10):
    """Run cmd with stdout and stderr on a PTY; return (exit code, output)."""
    master, slave = pty.openpty()
    proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=slave,
                            stderr=slave, env=env(lang),
                            start_new_session=True)
    os.close(slave)
    out = b''
    start = time.monotonic()
    sent = False
    while True:
        if interrupt_after is not None and not sent and \
                time.monotonic() - start > interrupt_after:
            # Ctrl+C signals the whole foreground process group.
            os.killpg(proc.pid, signal.SIGINT)
            sent = True
        r, _, _ = select.select([master], [], [], .05)
        if r:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                chunk = b''
            if not chunk and proc.poll() is not None:
                break
            out += chunk
        elif proc.poll() is not None:
            break
        if time.monotonic() - start > timeout:
            proc.kill()
            raise AssertionError(('stuck', cmd, out))
    os.close(master)
    return proc.wait(), out.decode('utf-8', 'replace')


def spin(*args):
    return ['sh', str(SPIN), *args]


# Syntax: POSIX sh, no bashisms.
r = subprocess.run(['sh', '-n', str(SPIN)], capture_output=True, text=True)
check('tools/spin parses as POSIX sh', r.returncode == 0, r.stderr)

# On a terminal: animated, then one final line, then the command's output.
code, out = on_pty(spin('Building thing', 'sh', '-c',
                        'sleep 0.6; echo built-output'))
check('terminal: exit code 0 on success', code == 0, out)
check('terminal: shows a braille spinner with the message',
      any(f'{c} Building thing' in out for c in BRAILLE), repr(out))
check('terminal: ends with "message: done (Ns)"',
      'Building thing: done (' in out, repr(out))
check("terminal: the command's output is shown after it",
      ': done (' in out and
      out.find('built-output') > out.find(': done ('), repr(out))
check('terminal: the spinner line is cleared, not left behind',
      '\r\033[K' in out, repr(out))

# Not a UTF-8 locale: plain ASCII frames.
code, out = on_pty(spin('Ascii', 'sleep', '0.4'), lang='C')
check('terminal, non-UTF-8 locale: ASCII spinner',
      any(f'{c} Ascii' in out for c in '|/-\\') and
      not any(c in out for c in BRAILLE), repr(out))

# Failure: same exit code, says so, and shows what the command printed.
code, out = on_pty(spin('Breaking', 'sh', '-c',
                        'echo some-error >&2; exit 7'))
check('terminal: failure keeps the exit code', code == 7, f'exit {code}')
check('terminal: failure says so and shows the output',
      'Breaking: failed' in out and 'some-error' in out, repr(out))

# Ctrl+C: the command is stopped too, the line is cleared, exit 130.
with tempfile.TemporaryDirectory(prefix='spin-test-') as td:
    pidfile = pathlib.Path(td) / 'pid'
    code, out = on_pty(spin('Waiting', 'sh', '-c',
                            f'echo $$ > {pidfile}; exec sleep 30'),
                       interrupt_after=.6)
    check('Ctrl+C: exits 130', code == 130, f'exit {code}: {out!r}')
    alive = False
    if pidfile.exists():
        pid = int(pidfile.read_text())
        time.sleep(.2)
        try:
            os.kill(pid, 0)
            alive = True
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    check('Ctrl+C: the command is stopped too',
          pidfile.exists() and not alive, 'still running' if alive else out)
    check('Ctrl+C: says it was interrupted', 'Waiting: interrupted' in out,
          repr(out))

# Not a terminal: no animation and no extra text; output and exit code pass
# straight through (logs, tests and pipes see exactly the command).
r = subprocess.run(spin('Quiet', 'sh', '-c', 'echo o; echo e >&2; exit 3'),
                   capture_output=True, text=True, env=env())
check('pipe: output and exit code pass through unchanged',
      (r.returncode, r.stdout, r.stderr) == (3, 'o\n', 'e\n'),
      (r.returncode, r.stdout, r.stderr))

# TERM=dumb: a terminal that can't redraw a line gets no animation.
master, slave = pty.openpty()
p = subprocess.run(spin('Dumb', 'true'), stdout=slave, stderr=slave,
                   env=env(TERM='dumb'))
os.close(slave)
r_, _, _ = select.select([master], [], [], .2)
try:
    data = os.read(master, 4096).decode() if r_ else ''
except OSError:  # EIO: the slave is closed and nothing was written
    data = ''
os.close(master)
check('TERM=dumb: no animation', p.returncode == 0 and 'Dumb' not in data,
      repr(data))

# The Makefile uses it for the slow, silent steps only.
mk = (ROOT / 'Makefile').read_text()
check('make build and make shell animate their slow step',
      'tools/spin "Building fido-auth"' in mk and
      'tools/spin "Building the test image"' in mk, '')

raise SystemExit(status)
